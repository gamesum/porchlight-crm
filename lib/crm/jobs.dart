import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../auth.dart';
import '../store.dart';
import '../team.dart';
import 'sales.dart';

enum JobStatus { scheduled, done }

/// What the crew goes out to do. Take-downs are seasonal only.
enum JobKind { install, takedown }

/// An install or take-down, at orgs/{org}/jobs/{id}. Made from an approved
/// quote, or from the seasonal route planner. When an install is marked done
/// the jobDone function moves the customer to Installed (which starts the
/// review-request automation); a seasonal one also sends the invoice and asks
/// for the take-down to be scheduled.
class Job {
  String id, customerId, customerName, quoteId, address, phone, notes;
  DateTime startAt;
  double hours;
  List<String> crew, crewNames;

  /// The crew member leading this job ('' when nobody was picked). With a
  /// lead, only they close the job out (lib/crew/crew.dart).
  String leadId, leadName;
  JobStatus status;
  DateTime? doneAt;

  /// When the crew tapped Start job (null: not started). With [doneAt] it
  /// gives how long the job really took.
  DateTime? startedAt;
  String startedBy;
  DateTime createdAt;
  JobKind kind;

  /// A seasonal customer's yearly hang or take-down, for [season] (the year
  /// the lights go up; see seasonOf).
  bool seasonal;
  int season;

  /// Place in the day's route, from 1. 0: not routed.
  int stop;
  double? lat, lng;

  Job({
    required this.id,
    required this.customerId,
    required this.startAt,
    this.customerName = '',
    this.quoteId = '',
    this.address = '',
    this.phone = '',
    this.notes = '',
    this.hours = 4,
    List<String>? crew,
    List<String>? crewNames,
    this.leadId = '',
    this.leadName = '',
    this.status = JobStatus.scheduled,
    this.doneAt,
    this.startedAt,
    this.startedBy = '',
    DateTime? createdAt,
    this.kind = JobKind.install,
    this.seasonal = false,
    this.season = 0,
    this.stop = 0,
    this.lat,
    this.lng,
  })  : crew = crew ?? [],
        crewNames = crewNames ?? [],
        createdAt = createdAt ?? DateTime.now();

  /// Up to a full day (8 h) it ends [hours] after it starts; longer jobs are
  /// that many work days, each [workDay] hours, ending on the last day.
  DateTime get endAt => jobEnd(startAt, hours);
  int get days => jobDays(hours);
  bool get isTakedown => kind == JobKind.takedown;
  bool get done => status == JobStatus.done;
  bool get started => startedAt != null;

  /// Start to finish, when both were tapped.
  Duration? get took => startedAt != null && doneAt != null && doneAt!.isAfter(startedAt!) ? doneAt!.difference(startedAt!) : null;
  String get label => isTakedown ? 'Take-down' : 'Install';

  Map<String, dynamic> toJson() => {
        'id': id,
        'customerId': customerId,
        'customerName': customerName,
        'quoteId': quoteId,
        'address': address,
        'phone': phone,
        'notes': notes,
        'startAt': Timestamp.fromDate(startAt),
        'hours': hours,
        'crew': crew,
        'crewNames': crewNames,
        'leadId': crew.contains(leadId) ? leadId : '',
        'leadName': crew.contains(leadId) ? leadName : '',
        'status': status.name,
        'doneAt': doneAt == null ? null : Timestamp.fromDate(doneAt!),
        'startedAt': startedAt == null ? null : Timestamp.fromDate(startedAt!),
        'startedBy': startedBy,
        'kind': kind.name,
        'seasonal': seasonal,
        'season': season,
        'stop': stop,
        'lat': lat,
        'lng': lng,
      };

  static DateTime? _t(Object? v) => v is Timestamp ? v.toDate() : null;

  factory Job.fromJson(Map<String, dynamic> j) => Job(
        id: j['id'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        customerName: j['customerName'] as String? ?? '',
        quoteId: j['quoteId'] as String? ?? '',
        address: j['address'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        notes: j['notes'] as String? ?? '',
        startAt: _t(j['startAt']) ?? DateTime.now(),
        hours: (j['hours'] as num? ?? 4).toDouble(),
        crew: [for (final c in (j['crew'] as List? ?? const [])) '$c'],
        crewNames: [for (final c in (j['crewNames'] as List? ?? const [])) '$c'],
        leadId: j['leadId'] as String? ?? '',
        leadName: j['leadName'] as String? ?? '',
        status: j['status'] == 'done' ? JobStatus.done : JobStatus.scheduled,
        doneAt: _t(j['doneAt']),
        startedAt: _t(j['startedAt']),
        startedBy: j['startedBy'] as String? ?? '',
        createdAt: _t(j['createdAt']),
        kind: j['kind'] == 'takedown' ? JobKind.takedown : JobKind.install,
        seasonal: j['seasonal'] == true,
        season: (j['season'] as num? ?? 0).toInt(),
        stop: (j['stop'] as num? ?? 0).toInt(),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
      );
}

/// Installs. Sellers see every job; anyone else sees the jobs they are on.
class Jobs extends ChangeNotifier {
  Jobs._();
  static final Jobs instance = Jobs._();

  final Map<String, Job> jobs = {};

  /// Man-hours per job (orgs/{org}/jobHours, added up on the server from the
  /// shifts clocked into it). Sellers, managers and the bookkeeper.
  final Map<String, ({int minutes, int people})> hours = {};

  /// Install date notices waiting their 5 minutes (job id -> when it sends).
  final Map<String, DateTime> noticeAt = {};
  StreamSubscription<dynamic>? _noticeSub;
  bool ready = false;
  String? _for;
  StreamSubscription<dynamic>? _sub, _hoursSub;

  CollectionReference<Map<String, dynamic>>? get _col {
    final org = team.orgId;
    return org == null ? null : FirebaseFirestore.instance.collection('orgs').doc(org).collection('jobs');
  }

  String get _uid => Auth.instance.user?.uid ?? '';

  void attach() {
    final me = team.me;
    final key = (team.orgId == null || _uid.isEmpty || me == null || !me.active)
        ? null
        : '${team.orgId}|$_uid|${sales.allowed}';
    if (key == _for) return;
    _sub?.cancel();
    _hoursSub?.cancel();
    _noticeSub?.cancel();
    hours.clear();
    noticeAt.clear();
    jobs.clear();
    ready = false;
    _for = key;
    if (key == null) {
      notifyListeners();
      return;
    }
    Query<Map<String, dynamic>> q = _col!;
    if (sales.allowed || team.isManager || team.isBookkeeper) {
      _hoursSub = FirebaseFirestore.instance.collection('orgs/${team.orgId}/jobHours').snapshots().listen((s) {
        hours
          ..clear()
          ..addEntries(s.docs.map((d) => MapEntry(d.id, (
                minutes: (d.data()['minutes'] as num? ?? 0).toInt(),
                people: (d.data()['people'] as num? ?? 0).toInt(),
              ))));
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: jobHours listener failed $e'));
    }
    if (sales.allowed) {
      _noticeSub = FirebaseFirestore.instance.collection('orgs/${team.orgId}/pendingNotices').snapshots().listen((s) {
        noticeAt
          ..clear()
          ..addEntries(s.docs.where((d) => d.data()['sendAt'] is Timestamp).map((d) => MapEntry(d.id, (d.data()['sendAt'] as Timestamp).toDate())));
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: pendingNotices listener failed $e'));
    }
    if (!sales.allowed) q = q.where('crew', arrayContains: _uid);
    _sub = q.snapshots().listen((s) {
      jobs
        ..clear()
        ..addEntries(s.docs.map((d) => MapEntry(d.id, Job.fromJson({...d.data(), 'id': d.id}))));
      ready = true;
      notifyListeners();
    }, onError: (Object e) {
      debugPrint('Porchlight: jobs listener failed $e');
      ready = true;
      notifyListeners();
    });
  }

  /// Don't send the waiting install notice.
  Future<String?> cancelNotice(String jobId) async {
    noticeAt.remove(jobId);
    notifyListeners();
    try {
      await FirebaseFirestore.instance.doc('orgs/${team.orgId}/pendingNotices/$jobId').delete();
      return null;
    } catch (_) {
      return 'Could not stop it. Check your connection.';
    }
  }

  /// "14.5 man-hours, 3 people", or '' when nobody clocked into it yet.
  String manHoursText(String jobId) {
    final h = hours[jobId];
    if (h == null || h.minutes <= 0) return '';
    final hrs = (h.minutes / 60).toStringAsFixed(h.minutes % 60 == 0 ? 0 : 1);
    return '$hrs man-hour${h.minutes == 60 ? '' : 's'}${h.people > 1 ? ', ${h.people} people' : ''}';
  }

  List<Job> get sorted => jobs.values.toList()..sort((a, b) => a.startAt.compareTo(b.startAt));
  List<Job> forCustomer(String id) => sorted.where((j) => j.customerId == id).toList();

  Future<String?> save(Job j) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    final isNew = j.id.isEmpty || !jobs.containsKey(j.id);
    if (j.id.isEmpty) j.id = Store.newId();
    jobs[j.id] = j;
    notifyListeners();
    final body = {...j.toJson(), 'updatedBy': _uid, 'updatedAt': FieldValue.serverTimestamp()};
    try {
      if (isNew) {
        await col.doc(j.id).set({...body, 'createdAt': FieldValue.serverTimestamp()});
      } else {
        await col.doc(j.id).update(body);
      }
      return null;
    } catch (e) {
      debugPrint('Porchlight: save job ${j.id} failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// A whole route at once: new stops and the re-timed ones, in one batch.
  Future<String?> saveAll(List<Job> list) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    final batch = FirebaseFirestore.instance.batch();
    for (final j in list) {
      final isNew = j.id.isEmpty || !jobs.containsKey(j.id);
      if (j.id.isEmpty) j.id = Store.newId();
      jobs[j.id] = j;
      final body = {...j.toJson(), 'updatedBy': _uid, 'updatedAt': FieldValue.serverTimestamp()};
      if (isNew) {
        batch.set(col.doc(j.id), {...body, 'createdAt': FieldValue.serverTimestamp()});
      } else {
        batch.update(col.doc(j.id), body);
      }
    }
    notifyListeners();
    try {
      await batch.commit();
      return null;
    } catch (e) {
      debugPrint('Porchlight: save route failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// Crew and sellers alike; only the status fields change, which is all
  /// the rules let crew touch.
  Future<String?> markDone(Job j, {bool done = true}) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    // Already where it should be (two crew tapping at once): nothing to write.
    if ((j.status == JobStatus.done) == done) return null;
    j
      ..status = done ? JobStatus.done : JobStatus.scheduled
      ..doneAt = done ? DateTime.now() : null;
    notifyListeners();
    try {
      await col.doc(j.id).update({
        'status': j.status.name,
        'doneAt': done ? FieldValue.serverTimestamp() : null,
        'updatedBy': _uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: job done failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// Start job (or undo a start tapped by mistake). Crew and sellers alike.
  Future<String?> start(Job j, {bool undo = false}) async {
    final col = _col;
    if (col == null) return 'Join a team first.';
    if (j.started != undo) return null;
    j
      ..startedAt = undo ? null : DateTime.now()
      ..startedBy = undo ? '' : _uid;
    notifyListeners();
    try {
      await col.doc(j.id).update({
        'startedAt': undo ? null : FieldValue.serverTimestamp(),
        'startedBy': undo ? '' : _uid,
        'updatedBy': _uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: job start failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  Future<String?> delete(Job j) async {
    jobs.remove(j.id);
    notifyListeners();
    try {
      await _col?.doc(j.id).delete();
      return null;
    } catch (e) {
      return 'Could not cancel. Check your connection.';
    }
  }
}

final jobs = Jobs.instance;

/// "Austin (lead), Jacob, Emma": the crew's names with the lead marked.
String crewLine(Job j) {
  final lead = j.leadId.isNotEmpty && j.crew.contains(j.leadId) ? j.leadName : '';
  return [for (final n in j.crewNames) lead.isNotEmpty && n == lead ? '$n (lead)' : n].join(', ');
}


/// Hours in a work day, for jobs that run several days.
const workDay = 8.0;

/// Work days a job of [hours] spans (1 up to a full day).
int jobDays(double hours) => hours <= workDay ? 1 : (hours / workDay).ceil();

/// When a job starting at [start] and lasting [hours] ends: same day up to a
/// full day, else on its last work day, [workDay] hours after the start time.
DateTime jobEnd(DateTime start, double hours) {
  final d = jobDays(hours);
  if (d == 1) return start.add(Duration(minutes: (hours * 60).round()));
  return start.add(Duration(days: d - 1, minutes: (workDay * 60).round()));
}

/// "30 min", "3 h", "Full day", "2 days", "1 week".
String fmtJobLength(double h) {
  if (h < 1) return '${(h * 60).round()} min';
  if (h < workDay) return '${h == h.roundToDouble() ? h.toInt() : h} h';
  if (h == workDay) return 'Full day';
  final d = jobDays(h);
  if (d == 5) return '1 week';
  return '$d days';
}

/// The lengths offered when scheduling a job.
const jobLengths = <double>[0.5, 1, 1.5, 2, 3, 4, 5, 6, 7, 8, 16, 24, 32, 40];
