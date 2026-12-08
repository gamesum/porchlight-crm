import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../auth.dart';
import '../models.dart';
import '../store.dart';
import '../team.dart';
import 'customer.dart';

/// Live copy of the team's customers. Closers and managers see everyone; a
/// setter sees the customers they brought in. Unlike doors, customers live
/// in Firestore only: they are shared between setter, closer and manager.
class Crm extends ChangeNotifier {
  Crm._();
  static final Crm instance = Crm._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  final Map<String, Customer> customers = {};
  bool ready = false;
  String? error;

  String? _for;
  StreamSubscription<dynamic>? _sub, _given;

  bool get seesAll => team.runsCrm || team.isCloser;

  CollectionReference<Map<String, dynamic>>? get _col {
    final org = team.orgId;
    return org == null ? null : _db.collection('orgs').doc(org).collection('customers');
  }

  /// Same contract as schedule.attach: call on every team change.
  void attach() {
    final uid = Auth.instance.user?.uid;
    final me = team.me;
    final key = (team.orgId == null || uid == null || me == null || !me.active)
        ? null
        : '${team.orgId}|$uid|${team.rolesKey}';
    if (key == _for) return;
    _sub?.cancel();
    _sub = null;
    _given?.cancel();
    _given = null;
    customers.clear();
    ready = false;
    error = null;
    _for = key;
    if (key == null) {
      notifyListeners();
      return;
    }
    Query<Map<String, dynamic>> q = _col!;
    if (!seesAll) q = _col!.where('ownerId', isEqualTo: uid);
    var first = true;
    // Someone who only sees their own customers also sees the ones whose
    // follow-up was assigned to them.
    final own = <String, Customer>{}, given = <String, Customer>{};
    Iterable<MapEntry<String, Customer>> rows(QuerySnapshot<Map<String, dynamic>> s) =>
        s.docs.map((d) => MapEntry(d.id, Customer.fromJson({...d.data(), 'id': d.id})));
    void publish() {
      customers
        ..clear()
        ..addAll(given)
        ..addAll(own);
      notifyListeners();
    }

    if (!seesAll) {
      _given = _col!.where('assignedTo', isEqualTo: uid).snapshots().listen((s) {
        given
          ..clear()
          ..addEntries(rows(s));
        publish();
      }, onError: (Object e) => debugPrint('Porchlight: assigned customers listener failed $e'));
    }
    _sub = q.snapshots().listen((s) {
      own
        ..clear()
        ..addEntries(rows(s));
      ready = true;
      error = null;
      publish();
      if (first) {
        first = false;
        unawaited(adoptDoors());
      }
    }, onError: (Object e) {
      debugPrint('Porchlight: customers listener failed $e');
      error = 'Could not load customers.';
      ready = true;
      notifyListeners();
    });
  }

  /// Sorted for the list: most recently touched first.
  List<Customer> get all => customers.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  Customer? forHouse(String houseId) => customers[houseId];

  // ---------- writing ----------

  String get _uid => Auth.instance.user?.uid ?? '';
  String get _myName => team.me?.name ?? '';

  /// Creates or updates [c]. Returns an error message, or null.
  Future<String?> save(Customer c) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    final isNew = !customers.containsKey(c.id);
    if (c.id.isEmpty) c.id = Store.newId();
    if (isNew && c.ownerId.isEmpty) {
      c.ownerId = _uid;
      c.ownerName = _myName;
    }
    c.updatedAt = DateTime.now();
    customers[c.id] = c;
    notifyListeners();
    final body = {
      ...c.toJson(),
      'updatedBy': _uid,
      'updatedAt': FieldValue.serverTimestamp(),
    };
    try {
      if (isNew) {
        await col.doc(c.id).set({...body, 'createdAt': FieldValue.serverTimestamp()});
      } else {
        body.remove('ownerId');
        body.remove('ownerName');
        await col.doc(c.id).update(body);
      }
      return null;
    } catch (e) {
      debugPrint('Porchlight: save customer ${c.id} failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// Keeps the customer behind a converted door in step with its lead.
  /// Called after the lead form saves.
  Future<void> syncHouse(House h) async {
    if (h.lead == null || h.id.isEmpty || _col == null) return;
    final old = customers[h.id];
    final before = old?.stage;
    final c = Customer.fromHouse(h, into: old, ownerId: _uid, ownerName: _myName);
    await save(c);
    if (before == null) {
      await log(c.id, ActKind.stage, 'Became a ${c.stage.label.toLowerCase()} from a door knock');
    } else if (before != c.stage) {
      await log(c.id, ActKind.stage, '${before.label} → ${c.stage.label}');
    }
  }

  /// Doors converted before the CRM existed, or while offline, become
  /// customers the first time the list loads.
  Future<void> adoptDoors() async {
    if (team.spying) return;
    for (final h in store.houses.values.toList()) {
      if (h.lead != null && !customers.containsKey(h.id)) await syncHouse(h);
    }
  }

  /// Moves [c] to [s]. Returns why it failed (and puts them back), or null.
  /// Ticks or clears "Qualified lead" (managers only, by the rules). Who and
  /// when go on the customer and their timeline; Reports counts them.
  Future<String?> setQualified(Customer c, bool on, {int amount = kQualifiedDefault}) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    if (amount < 0 || amount > 100000) return 'Enter an amount from \$0 to \$100,000.';
    final was = (c.qualified, c.qualifiedAt, c.qualifiedByName, c.qualifiedAmount);
    c
      ..qualified = on
      ..qualifiedAt = on ? DateTime.now() : null
      ..qualifiedByName = on ? _myName : ''
      ..qualifiedAmount = on ? amount : kQualifiedDefault;
    notifyListeners();
    try {
      await col.doc(c.id).update({
        'qualified': on,
        'qualifiedAt': on ? FieldValue.serverTimestamp() : null,
        'qualifiedBy': on ? _uid : '',
        'qualifiedByName': on ? _myName : '',
        'qualifiedAmount': on ? amount : 0,
        'updatedBy': _uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Porchlight: qualify ${c.id} failed $e');
      c
        ..qualified = was.$1
        ..qualifiedAt = was.$2
        ..qualifiedByName = was.$3
        ..qualifiedAmount = was.$4;
      notifyListeners();
      return 'Could not save. Check your connection.';
    }
    await log(c.id, ActKind.note, on ? 'Marked a qualified lead (\$$amount)' : 'No longer marked a qualified lead');
    return null;
  }

  /// Changes what a qualified lead pays marketing (managers only, by the rules).
  Future<String?> setQualifiedAmount(Customer c, int dollars) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    if (!c.qualified) return 'Mark them a qualified lead first.';
    if (dollars < 0 || dollars > 100000) return 'Enter an amount from \$0 to \$100,000.';
    if (dollars == c.qualifiedAmount) return null;
    final was = c.qualifiedAmount;
    c.qualifiedAmount = dollars;
    notifyListeners();
    try {
      await col.doc(c.id).update({
        'qualifiedAmount': dollars,
        'updatedBy': _uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Porchlight: qualified amount ${c.id} failed $e');
      c.qualifiedAmount = was;
      notifyListeners();
      return 'Could not save. Check your connection.';
    }
    await log(c.id, ActKind.note, 'Qualified lead amount set to \$$dollars');
    return null;
  }

  /// Archives [c] (off the list and pipeline) or brings them back.
  Future<String?> setArchived(Customer c, bool on) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    if (c.isArchived == on) return null;
    c.isArchived = on;
    notifyListeners();
    try {
      await col.doc(c.id).update({
        'archived': on,
        'updatedBy': _uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Porchlight: archive ${c.id} failed $e');
      c.isArchived = !on;
      notifyListeners();
      return 'Could not save. Check your connection.';
    }
    await log(c.id, ActKind.note, on ? 'Archived' : 'Unarchived');
    return null;
  }

  Future<String?> setStage(Customer c, Stage s) async {
    if (c.stage == s) return null;
    final from = c.stage, fromAt = c.stageAt;
    c.stage = s;
    c.stageAt = DateTime.now();
    final err = await save(c);
    if (err != null) {
      c
        ..stage = from
        ..stageAt = fromAt;
      notifyListeners();
      return err;
    }
    await log(c.id, ActKind.stage, '${from.label} → ${s.label}');
    return null;
  }

  /// Adds a line to the customer's timeline. Calls, texts and emails also
  /// count as the last time we reached them.
  /// [body] is what the customer was sent, word for word, for an email or text.
  Future<void> log(String customerId, ActKind kind, String text, {String body = ''}) async {
    final col = _col;
    if (col == null || text.trim().isEmpty) return;
    final words = body.trim();
    final reach = kind == ActKind.call || kind == ActKind.text || kind == ActKind.email;
    try {
      final ref = col.doc(customerId);
      await ref.collection('activity').add({
        'kind': kind.name,
        'text': text.trim().length > 2000 ? text.trim().substring(0, 2000) : text.trim(),
        'by': _uid,
        'byName': _myName,
        if (words.isNotEmpty) 'body': words.length > 8000 ? words.substring(0, 8000) : words,
        'at': FieldValue.serverTimestamp(),
      });
      final c = customers[customerId];
      if (reach && c != null) {
        c.lastContactAt = DateTime.now();
        await save(c);
      }
    } catch (e) {
      debugPrint('Porchlight: log activity failed $e');
    }
  }

  Stream<List<Activity>> activity(String customerId) {
    final col = _col;
    if (col == null) return Stream.value(const []);
    return col
        .doc(customerId)
        .collection('activity')
        .orderBy('at', descending: true)
        .limit(200)
        .snapshots()
        .map((q) => [for (final d in q.docs) Activity.fromJson(d.id, d.data())]);
  }

  /// Managers only (rules). The activity underneath goes with it.
  Future<String?> delete(Customer c) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    try {
      final acts = await col.doc(c.id).collection('activity').get();
      final b = _db.batch();
      for (final d in acts.docs) {
        b.delete(d.reference);
      }
      b.delete(col.doc(c.id));
      await b.commit();
      customers.remove(c.id);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: delete customer failed $e');
      return 'Could not delete.';
    }
  }
}

final crm = Crm.instance;
