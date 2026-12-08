import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import 'auth.dart';
import 'models.dart';
import 'store.dart';
import 'team.dart';

// ---------------------------------------------------------------------------
// The appointment calendar.
//
// A manager sets hours one day at a time: a first start time, a last start
// time, a block length (45 minutes by default) and how many appointments can
// run in the same block (one per closer). Nothing is bookable until they
// publish that day. The rules enforce it: a setter cannot even read a day
// that is still a draft.
//
//   orgs/{org}/days/{yyyy-MM-dd}      the hours for one day
//   orgs/{org}/slots/{date_slot_seat} one taken seat. The id is the lock: two
//                                     setters racing for the last seat both
//                                     try to create the same doc, and only
//                                     one create can win.
//   orgs/{org}/appointments/{id}      who, where, and what happened. Holds
//                                     customer details, so only the setter
//                                     who booked it, closers and managers
//                                     can read it.
//
// Times are minutes after local midnight. The whole team works one valley,
// so one clock is enough.
// ---------------------------------------------------------------------------

String dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// Local midnight for a `yyyy-MM-dd` key.
DateTime dayOf(String key) => DateTime.parse(key);

/// 1020 -> "5:00 PM".
String fmtMinutes(int m) => DateFormat('h:mm a').format(DateTime(2000, 1, 1, m ~/ 60, m % 60));

/// Block lengths a manager can pick. 45 is the default.
const blockChoices = [30, 45, 60, 90];

/// One day's hours.
class DayHours {
  final String date;
  int start, last, step, seats;
  Set<int> closed;
  bool published;
  DateTime? publishedAt;

  DayHours({
    required this.date,
    this.start = 10 * 60,
    this.last = 19 * 60,
    this.step = 45,
    this.seats = 1,
    Set<int>? closed,
    this.published = false,
    this.publishedAt,
  }) : closed = closed ?? {};

  /// Every block start from [start] up to and including [last].
  List<int> get slots => [for (var m = start; m <= last; m += step) m];

  /// Blocks a setter can book (not removed by the manager).
  List<int> get openSlots => slots.where((m) => !closed.contains(m)).toList();

  DateTime at(int slot) {
    final d = dayOf(date);
    return DateTime(d.year, d.month, d.day, slot ~/ 60, slot % 60);
  }

  bool fits(int slot) =>
      slot >= start && slot <= last && (slot - start) % step == 0 && !closed.contains(slot);

  /// Same hours on another day, as an unpublished draft.
  DayHours copyTo(String other) =>
      DayHours(date: other, start: start, last: last, step: step, seats: seats, closed: {...closed});

  Map<String, dynamic> toJson() => {
        'date': date,
        'start': start,
        'last': last,
        'step': step,
        'seats': seats,
        'closed': (closed.toList()..sort()),
        'published': published,
        'publishedAt': publishedAt == null ? null : Timestamp.fromDate(publishedAt!),
      };

  factory DayHours.fromJson(Map<String, dynamic> j) => DayHours(
        date: j['date'] as String,
        start: (j['start'] as num).toInt(),
        last: (j['last'] as num).toInt(),
        step: (j['step'] as num? ?? 45).toInt(),
        seats: (j['seats'] as num? ?? 1).toInt(),
        closed: {for (final c in (j['closed'] as List? ?? const [])) (c as num).toInt()},
        published: j['published'] == true,
        publishedAt: (j['publishedAt'] as Timestamp?)?.toDate(),
      );
}

/// One taken seat in one block. Visible to the whole team, so everyone can
/// see what is open, but it carries no customer details.
class SlotLock {
  final String id, date, setterId, setterName, apptId;
  final int slot, seat;
  const SlotLock(this.id, this.date, this.slot, this.seat, this.setterId, this.setterName, this.apptId);

  factory SlotLock.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return SlotLock(
      d.id,
      j['date'] as String? ?? '',
      (j['slot'] as num? ?? 0).toInt(),
      (j['seat'] as num? ?? 0).toInt(),
      j['setterId'] as String? ?? '',
      j['setterName'] as String? ?? '',
      j['apptId'] as String? ?? '',
    );
  }
}

String lockId(String date, int slot, int seat) => '${date}_${slot}_$seat';

enum ApptStatus { booked, sold, noSale, noShow, cancelled }

extension ApptStatusX on ApptStatus {
  String get label => switch (this) {
        ApptStatus.booked => 'Booked',
        ApptStatus.sold => 'Sold',
        ApptStatus.noSale => 'No sale',
        ApptStatus.noShow => 'No show',
        ApptStatus.cancelled => 'Cancelled',
      };

  bool get open => this == ApptStatus.booked;

  static ApptStatus parse(String? s) =>
      ApptStatus.values.firstWhere((e) => e.name == s, orElse: () => ApptStatus.booked);
}

/// What a setter fills in for the customer. Copied from the lead.
class ApptDetails {
  final String houseId, customer, phone, address, notes, deciders;

  /// The CRM customer it is for, when booked from their page.
  final String customerId;
  final double? lat, lng;
  const ApptDetails({
    this.houseId = '',
    this.customerId = '',
    this.customer = '',
    this.phone = '',
    this.address = '',
    this.notes = '',
    this.deciders = '',
    this.lat,
    this.lng,
  });

  Map<String, dynamic> toJson() => {
        'houseId': houseId,
        'customer': _cap(customer, 120),
        'phone': _cap(phone, 32),
        'address': _cap(address, 200),
        'notes': _cap(notes, 2000),
        'deciders': _cap(deciders, 16),
        'lat': lat,
        'lng': lng,
        if (customerId.isNotEmpty) 'customerId': customerId,
      };

  static String _cap(String s, int n) => s.length <= n ? s : s.substring(0, n);
}

class Appt {
  final String id, date;
  final int slot, seat;
  final DateTime startAt, endAt;
  final String setterId, setterName, closerId, closerName;
  final ApptDetails details;
  final ApptStatus status;
  final DateTime? updatedAt;

  const Appt({
    required this.id,
    required this.date,
    required this.slot,
    required this.seat,
    required this.startAt,
    required this.endAt,
    required this.setterId,
    required this.setterName,
    required this.closerId,
    required this.closerName,
    required this.details,
    required this.status,
    this.updatedAt,
  });

  bool get mine => setterId == Auth.instance.user?.uid;
  bool get mineToClose => closerId.isNotEmpty && closerId == Auth.instance.user?.uid;
  bool get past => endAt.isBefore(DateTime.now());

  factory Appt.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Appt(
      id: d.id,
      date: j['date'] as String? ?? '',
      slot: (j['slot'] as num? ?? 0).toInt(),
      seat: (j['seat'] as num? ?? 0).toInt(),
      startAt: (j['startAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      endAt: (j['endAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      setterId: j['setterId'] as String? ?? '',
      setterName: j['setterName'] as String? ?? '',
      closerId: j['closerId'] as String? ?? '',
      closerName: j['closerName'] as String? ?? '',
      details: ApptDetails(
        houseId: j['houseId'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        customer: j['customer'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        address: j['address'] as String? ?? '',
        notes: j['notes'] as String? ?? '',
        deciders: j['deciders'] as String? ?? '',
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
      ),
      status: ApptStatusX.parse(j['status'] as String?),
      updatedAt: (j['updatedAt'] as Timestamp?)?.toDate(),
    );
  }
}

/// One block on one day, as the calendar draws it.
class SlotView {
  final int slot, seats, taken;
  final bool closed;
  final List<Appt> appts; // the ones this person is allowed to see
  const SlotView(this.slot, this.seats, this.taken, this.closed, this.appts);
  int get left => closed ? 0 : (seats - taken).clamp(0, seats);
  bool get full => left == 0;
}

class _Refused implements Exception {
  final String msg;
  _Refused(this.msg);
}

/// Live copy of the calendar for the signed-in person's team.
class Schedule extends ChangeNotifier {
  Schedule._();
  static final Schedule instance = Schedule._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  final Map<String, DayHours> days = {};
  final Map<String, List<SlotLock>> _locks = {};
  final Map<String, Appt> appts = {};
  bool ready = false;
  String? error;

  String? _for;
  final List<StreamSubscription<dynamic>> _subs = [];

  /// Closers and managers see every appointment; a setter sees their own.
  bool get seesAll => team.runsCrm || team.isCloser;

  CollectionReference<Map<String, dynamic>>? _col(String name) {
    final org = team.orgId;
    return org == null ? null : _db.collection('orgs').doc(org).collection(name);
  }

  /// Starts (or restarts) the listeners for whoever is signed in. Safe to
  /// call on every team change; it only does work when the person, their
  /// team or their role changed.
  void attach() {
    final uid = Auth.instance.user?.uid;
    final me = team.me;
    final key = (team.orgId == null || uid == null || me == null || !me.active)
        ? null
        : '${team.orgId}|$uid|${team.rolesKey}';
    if (key == _for) return;
    _detach();
    _for = key;
    if (key == null) {
      notifyListeners();
      return;
    }
    final from = dayKey(DateTime.now().subtract(const Duration(days: 14)));

    // A setter's query has to say published == true, or the rules refuse it.
    Query<Map<String, dynamic>> dq = _col('days')!.where('date', isGreaterThanOrEqualTo: from);
    if (!team.isManager) dq = _col('days')!.where('published', isEqualTo: true).where('date', isGreaterThanOrEqualTo: from);
    _subs.add(dq.snapshots().listen((q) {
      days
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, DayHours.fromJson({...d.data(), 'date': d.id}))));
      ready = true;
      error = null;
      notifyListeners();
    }, onError: _onError));

    _subs.add(_col('slots')!.where('date', isGreaterThanOrEqualTo: from).snapshots().listen((q) {
      _locks.clear();
      for (final d in q.docs) {
        final l = SlotLock.fromDoc(d);
        (_locks[l.date] ??= []).add(l);
      }
      notifyListeners();
    }, onError: _onError));

    Query<Map<String, dynamic>> aq = _col('appointments')!.where('date', isGreaterThanOrEqualTo: from);
    if (!seesAll) {
      aq = _col('appointments')!.where('setterId', isEqualTo: uid).where('date', isGreaterThanOrEqualTo: from);
    }
    _subs.add(aq.snapshots().listen((q) {
      appts
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Appt.fromDoc(d))));
      notifyListeners();
    }, onError: _onError));
  }

  void _onError(Object e) {
    debugPrint('Porchlight: calendar listener failed $e');
    error = 'Could not load the calendar.';
    ready = true;
    notifyListeners();
  }

  void _detach() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    days.clear();
    _locks.clear();
    appts.clear();
    ready = false;
    error = null;
  }

  // ---------- reading ----------

  List<SlotLock> locksOn(String date) => _locks[date] ?? const [];

  /// The blocks for a day, with how full each one is. Empty when the day has
  /// no hours (or, for a setter, is not published).
  List<SlotView> slotsFor(String date) {
    final h = days[date];
    if (h == null) return const [];
    final locks = locksOn(date);
    final dayAppts = apptsOn(date);
    return [
      for (final s in h.slots)
        SlotView(
          s,
          h.seats,
          locks.where((l) => l.slot == s).length,
          h.closed.contains(s),
          dayAppts.where((a) => a.slot == s).toList(),
        ),
    ];
  }

  /// Visible, non-cancelled appointments on a day, earliest first.
  List<Appt> apptsOn(String date) => appts.values
      .where((a) => a.date == date && a.status != ApptStatus.cancelled)
      .toList()
    ..sort((a, b) => a.startAt.compareTo(b.startAt));

  /// Bookable seats left on a day, counting only blocks still ahead.
  int openOn(String date) {
    final h = days[date];
    if (h == null || !h.published) return 0;
    final now = DateTime.now();
    return slotsFor(date).where((v) => h.at(v.slot).isAfter(now)).fold(0, (n, v) => n + v.left);
  }

  /// Upcoming, still-booked appointments. [mineOnly] narrows a closer's or
  /// manager's view to the ones they booked or are closing.
  List<Appt> upcoming({bool mineOnly = false}) {
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    return appts.values
        .where((a) => a.status == ApptStatus.booked && a.endAt.isAfter(cutoff))
        .where((a) => !mineOnly || a.mine || a.mineToClose)
        .toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
  }

  /// Published days from today on that still have a seat open.
  List<String> openDays() {
    final today = dayKey(DateTime.now());
    return (days.keys.where((d) => d.compareTo(today) >= 0 && openOn(d) > 0).toList()..sort());
  }

  // ---------- setters ----------

  /// Books the first free seat in a block. Needs a connection: the whole
  /// point is that two setters cannot both take the last seat.
  Future<(Appt?, String?)> book(String date, int slot, ApptDetails details) async {
    final uid = Auth.instance.user?.uid;
    final days = _col('days'), slots = _col('slots'), appts = _col('appointments');
    if (uid == null || days == null || slots == null || appts == null) return (null, 'Not signed in.');
    final ref = appts.doc();
    try {
      final booked = await _db.runTransaction<Appt>((tx) async {
        // Read the day fresh, so a manager's last-second change wins.
        final ds = await tx.get(days.doc(date));
        if (!ds.exists) throw _Refused('Those times are not open yet.');
        final h = DayHours.fromJson({...ds.data()!, 'date': date});
        if (!h.published) throw _Refused('Those times are not open yet.');
        if (!h.fits(slot)) throw _Refused('That time was just removed. Pick another.');
        final start = h.at(slot);
        if (start.isBefore(DateTime.now())) throw _Refused('That time has already passed.');

        int? seat;
        for (var i = 0; i < h.seats; i++) {
          final s = await tx.get(slots.doc(lockId(date, slot, i)));
          if (!s.exists) {
            seat = i;
            break;
          }
        }
        if (seat == null) throw _Refused('Someone just took that time. Pick another.');

        final name = team.me?.name ?? Auth.instance.suggestedName;
        final end = start.add(Duration(minutes: h.step));
        tx.set(slots.doc(lockId(date, slot, seat)), {
          'date': date,
          'slot': slot,
          'seat': seat,
          'setterId': uid,
          'setterName': name,
          'apptId': ref.id,
          'createdAt': FieldValue.serverTimestamp(),
        });
        tx.set(ref, {
          'date': date,
          'slot': slot,
          'seat': seat,
          'startAt': Timestamp.fromDate(start),
          'endAt': Timestamp.fromDate(end),
          'label': DateFormat("EEE, MMM d 'at' h:mm a").format(start),
          'setterId': uid,
          'setterName': name,
          'closerId': '',
          'closerName': '',
          ...details.toJson(),
          'status': ApptStatus.booked.name,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
          'updatedBy': uid,
        });
        return Appt(
          id: ref.id,
          date: date,
          slot: slot,
          seat: seat,
          startAt: start,
          endAt: end,
          setterId: uid,
          setterName: name,
          closerId: '',
          closerName: '',
          details: details,
          status: ApptStatus.booked,
        );
      });
      return (booked, null);
    } on _Refused catch (e) {
      return (null, e.msg);
    } catch (e) {
      debugPrint('Porchlight: booking failed $e');
      if (e is FirebaseException && e.code == 'unavailable') {
        return (null, 'Booking needs a connection. Try again when you have signal.');
      }
      if (e is FirebaseException && e.code == 'permission-denied') {
        return (null, 'That time is not open for booking.');
      }
      return (null, 'Could not book that time.');
    }
  }

  /// Cancels a booking and frees its seat for somebody else.
  /// A manager or marketer books any time, open block or not: no seat lock,
  /// so nothing stops two at once. It shows on the calendar under that day.
  Future<(Appt?, String?)> bookAt(DateTime start, ApptDetails details, {int minutes = 60}) async {
    final uid = Auth.instance.user?.uid;
    final appts = _col('appointments');
    if (uid == null || appts == null) return (null, 'Not signed in.');
    if (start.isBefore(DateTime.now())) return (null, 'That time has already passed.');
    final ref = appts.doc();
    final name = team.me?.name ?? Auth.instance.suggestedName;
    final date = DateFormat('yyyy-MM-dd').format(start), slot = start.hour * 60 + start.minute;
    final end = start.add(Duration(minutes: minutes));
    try {
      await ref.set({
        'date': date,
        'slot': slot,
        'seat': 0,
        'startAt': Timestamp.fromDate(start),
        'endAt': Timestamp.fromDate(end),
        'label': DateFormat("EEE, MMM d 'at' h:mm a").format(start),
        'setterId': uid,
        'setterName': name,
        'closerId': '',
        'closerName': '',
        ...details.toJson(),
        'status': ApptStatus.booked.name,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
      return (
        Appt(
          id: ref.id,
          date: date,
          slot: slot,
          seat: 0,
          startAt: start,
          endAt: end,
          setterId: uid,
          setterName: name,
          closerId: '',
          closerName: '',
          details: details,
          status: ApptStatus.booked,
        ),
        null
      );
    } catch (e) {
      debugPrint('Porchlight: bookAt failed $e');
      return (null, 'Could not book. Check your connection.');
    }
  }

  Future<String?> cancel(Appt a) async {
    final slots = _col('slots'), appts = _col('appointments');
    final uid = Auth.instance.user?.uid;
    if (slots == null || appts == null || uid == null) return 'Not signed in.';
    try {
      final b = _db.batch()
        ..update(appts.doc(a.id), {
          'status': ApptStatus.cancelled.name,
          'updatedAt': FieldValue.serverTimestamp(),
          'updatedBy': uid,
        })
        ..delete(slots.doc(lockId(a.date, a.slot, a.seat)));
      await b.commit();
      return null;
    } catch (e) {
      debugPrint('Porchlight: cancel failed $e');
      return 'Could not cancel. Check your connection.';
    }
  }

  /// Keeps the appointment in step when the lead behind it is edited.
  Future<void> updateDetails(String apptId, ApptDetails d) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return;
    try {
      await _col('appointments')?.doc(apptId).update({
        ...d.toJson(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
    } catch (e) {
      debugPrint('Porchlight: appointment update failed $e');
    }
  }

  // ---------- closers and managers ----------

  Future<String?> setStatus(Appt a, ApptStatus s) => _patch(a, {'status': s.name});

  /// Hands the appointment to a closer. Null takes it back off them. A closer
  /// can only ever assign themselves; the rules hold that line.
  Future<String?> assignCloser(Appt a, Member? m) =>
      _patch(a, {'closerId': m?.uid ?? '', 'closerName': m?.name ?? ''});

  Future<String?> _patch(Appt a, Map<String, dynamic> patch) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    try {
      await _col('appointments')?.doc(a.id).update({
        ...patch,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: appointment patch failed $e');
      return 'Could not save that.';
    }
  }

  // ---------- managers ----------

  /// The hours the manager set most recently, to start a new day from.
  DayHours template(String date) {
    final latest = days.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    return latest.isEmpty ? DayHours(date: date) : latest.first.copyTo(date);
  }

  /// Saves one day's hours. [publish] true opens it to setters, false takes
  /// it back to a draft, null leaves that alone.
  Future<String?> saveDay(DayHours h, {bool? publish}) async {
    final col = _col('days');
    final uid = Auth.instance.user?.uid;
    if (col == null || uid == null) return 'Not signed in.';
    if (!team.isManager) return 'Only a manager can set hours.';
    if (h.last < h.start) return 'The last start time has to be after the first.';
    if (h.slots.length > 64) return 'That is too many blocks for one day.';
    if (publish != null) {
      if (publish && !h.published) h.publishedAt = DateTime.now();
      h.published = publish;
    }
    if (h.published && h.openSlots.isEmpty) return 'Every block is closed. Open at least one to publish.';
    try {
      await col.doc(h.date).set({
        ...h.toJson(),
        // The rules need a time within a few minutes of now, so the server
        // stamps it.
        if (publish == true) 'publishedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: saveDay failed $e');
      return 'Could not save those hours.';
    }
  }

  /// Removes a day's hours. Only while nothing is booked on it.
  Future<String?> clearDay(String date) async {
    if (locksOn(date).isNotEmpty) return 'Appointments are booked that day. Unpublish it instead.';
    try {
      await _col('days')?.doc(date).delete();
      return null;
    } catch (e) {
      debugPrint('Porchlight: clearDay failed $e');
      return 'Could not clear that day.';
    }
  }
}

final schedule = Schedule.instance;

/// Copies a lead onto an appointment.
ApptDetails detailsFor(House h) {
  final l = h.lead;
  return ApptDetails(
    houseId: h.id,
    customer: l?.name ?? '',
    phone: l?.phone ?? '',
    address: h.fullAddress,
    notes: l?.notes ?? '',
    deciders: l?.deciders ?? '',
    lat: h.lat,
    lng: h.lng,
  );
}

/// Points the setter's own lead at a new booking. A status change, not a
/// knock, so it does not count as a door.
void linkHouse(House h, Appt a) {
  store.log(h, KnockStatus.appointment, atDoor: false, apply: (x) {
    x.lead ??= Lead();
    x.lead!.apptAt = a.startAt;
    x.lead!.apptId = a.id;
  });
}

/// After a cancel, the lead goes back to Interested with no time, if it is
/// on this phone and still points at that booking.
void unlinkHouse(Appt a) {
  final h = store.houses[a.details.houseId];
  if (h == null || h.lead?.apptId != a.id) return;
  store.log(h, KnockStatus.interested, atDoor: false, apply: (x) {
    x.lead!.apptAt = null;
    x.lead!.apptId = '';
  });
}
