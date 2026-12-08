import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../auth.dart';
import '../team.dart';
import 'crm.dart';
import 'customer.dart';
import 'sales.dart';

/// One text, email or call with a customer, at orgs/{org}/messages/{id}.
/// Functions write them (every text, every one-to-one email, twilioInbound
/// for replies, and every call in or out as channel 'call'). Blasts are not here.
class Msg {
  final String id, channel, phone, email, customerId, dir, subject, body, byName;
  final bool read;
  final DateTime? at;

  /// Calls only: ringing, answered, missed (in) or busy, no-answer... (out);
  /// seconds talked; how it went (a [CallDisposition] name) and who said so.
  final String status, disposition, dispositionByName;
  final int secs;
  Msg({
    required this.id,
    this.channel = 'text',
    this.phone = '',
    this.email = '',
    this.customerId = '',
    this.dir = 'out',
    this.subject = '',
    this.body = '',
    this.byName = '',
    this.read = true,
    this.at,
    this.status = '',
    this.secs = 0,
    this.disposition = '',
    this.dispositionByName = '',
  });

  bool get incoming => dir == 'in';
  bool get isEmail => channel == 'email';
  bool get isCall => channel == 'call';
  bool get missed => isCall && incoming && status == 'missed';
  bool get talked => isCall && status == 'answered';

  /// "Missed call", "Incoming call · 3 min", "Outgoing call · no answer".
  String get callLabel {
    final len = secs < 60 ? '$secs sec' : '${(secs / 60).round()} min';
    if (incoming) {
      return switch (status) {
        'missed' => 'Missed call',
        'answered' => 'Incoming call · $len',
        _ => 'Incoming call',
      };
    }
    return switch (status) {
      'answered' => 'Outgoing call · $len',
      'busy' => 'Outgoing call · busy',
      'failed' => 'Outgoing call · did not go through',
      'canceled' => 'Outgoing call · hung up',
      _ => 'Outgoing call · no answer',
    };
  }

  /// The conversation it belongs to: a phone number, or "email:" an address.
  String get key => isEmail ? 'email:$email' : phone;

  factory Msg.fromJson(String id, Map<String, dynamic> j) => Msg(
        id: id,
        channel: j['channel'] as String? ?? 'text',
        phone: j['phone'] as String? ?? '',
        email: (j['email'] as String? ?? '').toLowerCase(),
        customerId: j['customerId'] as String? ?? '',
        dir: j['dir'] as String? ?? 'out',
        subject: j['subject'] as String? ?? '',
        body: j['body'] as String? ?? '',
        byName: j['byName'] as String? ?? '',
        read: j['read'] != false,
        status: j['status'] as String? ?? '',
        secs: (j['secs'] as num?)?.toInt() ?? 0,
        disposition: j['disposition'] as String? ?? '',
        dispositionByName: j['dispositionByName'] as String? ?? '',
        // Just written: the server time is still pending, so it sorts last.
        at: (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
      );
}

/// One conversation: every text with one phone number, or every email with
/// one address, newest last.
class Thread {
  final String key;
  final List<Msg> msgs;
  Thread(this.key, this.msgs);

  bool get isEmail => msgs.first.isEmail;
  String get phone => msgs.first.phone;
  String get email => msgs.first.email;
  Msg get last => msgs.last;
  int get unread => msgs.where((m) => m.incoming && !m.read).length;
  String get customerId => msgs.lastWhere((m) => m.customerId.isNotEmpty, orElse: () => msgs.last).customerId;
  Customer? get customer => crm.customers[customerId];
}

/// "(801) 555-0123" from "+18015550123".
String prettyPhone(String p) {
  final d = p.replaceAll(RegExp(r'\D'), '');
  final ten = d.length == 11 && d.startsWith('1') ? d.substring(1) : d;
  return ten.length == 10 ? '(${ten.substring(0, 3)}) ${ten.substring(3, 6)}-${ten.substring(6)}' : p;
}

/// "+18015550123" from anything that looks like a US number, else ''.
String e164(String raw) {
  final d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.length == 10) return '+1$d';
  if (d.length == 11 && d.startsWith('1')) return '+$d';
  return '';
}

/// The Texts inbox: closers and managers (the ones who may text from the
/// company number). Lives next to crm, comms and sales.
class Texts extends ChangeNotifier {
  Texts._();
  static final Texts instance = Texts._();

  final Map<String, Msg> _msgs = {};
  final Map<String, bool> paused = {}; // customerId -> follow-up paused or stopped
  final Map<String, String> stopReason = {};
  String? _for;
  StreamSubscription<dynamic>? _sub, _fuSub;

  bool get allowed => sales.allowed;

  CollectionReference<Map<String, dynamic>>? _col(String name) {
    final org = team.orgId;
    return org == null ? null : FirebaseFirestore.instance.collection('orgs').doc(org).collection(name);
  }

  void attach() {
    final uid = Auth.instance.user?.uid;
    final key = (team.orgId == null || uid == null || !allowed) ? null : '${team.orgId}|$uid';
    if (key == _for) return;
    _sub?.cancel();
    _fuSub?.cancel();
    _msgs.clear();
    paused.clear();
    stopReason.clear();
    _for = key;
    if (key != null) {
      _sub = _col('messages')!.orderBy('at', descending: true).limit(1500).snapshots().listen((q) {
        _msgs
          ..clear()
          ..addEntries(q.docs.map((d) => MapEntry(d.id, Msg.fromJson(d.id, d.data()))));
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: messages failed $e'));
      _fuSub = _col('followUps')!.snapshots().listen((q) {
        paused.clear();
        stopReason.clear();
        for (final d in q.docs) {
          final j = d.data();
          if (j['paused'] == true || j['stoppedAt'] != null) paused[d.id] = true;
          if (j['stoppedAt'] != null) stopReason[d.id] = j['reason'] as String? ?? '';
        }
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: follow-ups failed $e'));
    }
    notifyListeners();
  }

  /// Conversations, the newest first.
  List<Thread> get threads {
    final by = <String, List<Msg>>{};
    for (final m in _msgs.values) {
      by.putIfAbsent(m.key, () => []).add(m);
    }
    final out = [
      for (final e in by.entries) Thread(e.key, e.value..sort((a, b) => a.at!.compareTo(b.at!))),
    ]..sort((a, b) => b.last.at!.compareTo(a.last.at!));
    return out;
  }

  int get unread => _msgs.values.where((m) => m.incoming && !m.read).length;

  /// Every call, in and out, newest first.
  List<Msg> get calls => _msgs.values.where((m) => m.isCall).toList()..sort((a, b) => b.at!.compareTo(a.at!));

  /// Missed calls nobody has marked yet.
  int get missedOpen => _msgs.values.where((m) => m.missed && m.disposition.isEmpty).length;

  /// How a call went. Returns an error to show, or null.
  Future<String?> setDisposition(Msg m, String disposition) async {
    try {
      await _col('messages')!.doc(m.id).update({
        'read': true,
        'disposition': disposition,
        'dispositionBy': Auth.instance.user?.uid ?? '',
        'dispositionByName': team.me?.name ?? '',
        'dispositionAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: call disposition failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  Thread? threadFor(String phone) {
    final p = e164(phone);
    return threads.where((t) => t.key == p).firstOrNull;
  }

  Thread? threadForEmail(String email) {
    final k = 'email:${email.toLowerCase()}';
    return threads.where((t) => t.key == k).firstOrNull;
  }

  /// Emails a customer from the company address. Returns an error to show, or null.
  Future<String?> email(String customerId, String subject, String body) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      await FirebaseFunctions.instance.httpsCallable('sendEmail').call<Map<String, dynamic>>(
          {'org': org, 'customerId': customerId, 'subject': subject.trim(), 'body': body.trim()});
      return null;
    } on FirebaseFunctionsException catch (e) {
      return e.message ?? 'The email did not go through.';
    } catch (_) {
      return 'The email did not go through. Check your connection.';
    }
  }

  Future<void> markRead(Thread t) async {
    final col = _col('messages');
    if (col == null) return;
    for (final m in t.msgs.where((m) => m.incoming && !m.read)) {
      try {
        await col.doc(m.id).update({'read': true});
      } catch (e) {
        debugPrint('Porchlight: mark read failed $e');
      }
    }
  }

  /// Sends from the company number. Returns an error to show, or null.
  Future<String?> reply(String phone, String body) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      await FirebaseFunctions.instance.httpsCallable('replyText').call<Map<String, dynamic>>(
          {'org': org, 'phone': e164(phone), 'body': body.trim()});
      return null;
    } on FirebaseFunctionsException catch (e) {
      return (e.message ?? '').contains('texting-not-set-up') ? 'Texting is not set up yet.' : (e.message ?? 'The text did not go through.');
    } catch (_) {
      return 'The text did not go through. Check your connection.';
    }
  }

  /// Pause or resume one lead's automatic follow-up. Resuming also clears a
  /// stop from their reply.
  Future<String?> setFollowUpPaused(String customerId, bool pause) async {
    try {
      await _col('followUps')!.doc(customerId).set({
        'paused': pause,
        'stoppedAt': null,
        'reason': pause ? 'paused' : '',
        'by': Auth.instance.user?.uid ?? '',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: follow-up pause failed $e');
      return 'Could not save. Check your connection.';
    }
  }
}

final texts = Texts.instance;
