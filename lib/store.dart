import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth.dart';
import 'models.dart';
import 'team.dart';

/// One clock-in / clock-out shift. Finished sessions are kept as the timesheet.
class Session {
  final DateTime start;
  DateTime? end;
  int doors;

  /// The cloud doc (sessions/{repId}_{original start ms}); set when read from
  /// the cloud. A manager's edit can move [start] but never the doc id.
  String? docId;

  /// Who last corrected this shift by hand ('' = nobody).
  String editedBy;

  /// The install this shift was clocked into ('' = not on a job: shop,
  /// office, door knocking). Adds up to the job's man-hours (jobHours).
  String jobId, jobName;
  Session(this.start, {this.end, this.doors = 0, this.docId, this.editedBy = '', this.jobId = '', this.jobName = ''});

  /// The start the doc id was made from, which is how this shift is matched
  /// to the phone's copy after a manager moves its start.
  int get key {
    final id = docId;
    final i = id?.lastIndexOf('_') ?? -1;
    return (i < 0 ? null : int.tryParse(id!.substring(i + 1))) ?? start.millisecondsSinceEpoch;
  }

  bool get running => end == null;

  /// A manager saved this shift's real clock-out, so all of it counts.
  bool get confirmed => end != null && editedBy.isNotEmpty;

  /// Where the shift stops counting: its clock-out (or now), but no more
  /// than [Store.maxShift] after clock-in unless a manager confirmed it, so
  /// a forgotten clock-out can't invent a 3-day shift while a real long day
  /// a manager has checked counts in full.
  DateTime get countedEnd {
    final raw = end ?? DateTime.now();
    if (confirmed) return raw;
    final cap = start.add(Store.maxShift);
    return raw.isAfter(cap) ? cap : raw;
  }

  /// Over the cap and not yet confirmed by a manager: its hours need checking.
  bool get overCap => !confirmed && (end ?? DateTime.now()).difference(start) > Store.maxShift;

  /// Length so far, as counted (see [countedEnd]).
  Duration get length => countedEnd.difference(start);

  Map<String, dynamic> toJson() => {
        'start': start.millisecondsSinceEpoch,
        'end': end?.millisecondsSinceEpoch,
        'doors': doors,
        if (docId != null) 'docId': docId,
        if (jobId.isNotEmpty) 'jobId': jobId,
        if (jobName.isNotEmpty) 'jobName': jobName,
      };

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        DateTime.fromMillisecondsSinceEpoch((j['start'] as num).toInt()),
        end: j['end'] == null ? null : DateTime.fromMillisecondsSinceEpoch((j['end'] as num).toInt()),
        doors: (j['doors'] as num? ?? 0).toInt(),
        docId: j['docId'] as String?,
        jobId: j['jobId'] as String? ?? '',
        jobName: j['jobName'] as String? ?? '',
      );
}

class Stats {
  int doors = 0, notHome = 0, talks = 0, appts = 0, leads = 0, shifts = 0;
  Duration time = Duration.zero;
  final Map<KnockStatus, int> byStatus = {};

  /// Doors per hour on the clock. 0 when no time is logged.
  double get doorsPerHour {
    final h = time.inSeconds / 3600;
    return h <= 0 ? 0 : doors / h;
  }

  /// Share of doors that turned into a real conversation.
  double get contactRate => doors == 0 ? 0 : talks / doors;

  /// Doors it takes to book one appointment.
  double get doorsPerAppt => appts == 0 ? 0 : doors / appts;
}

/// Numbers for a set of houses and shifts inside a window. Shared by the
/// phone's own data and a rep's data fetched for a manager.
Stats computeStats(Iterable<House> houses, List<Session> shifts, DateTime? since) {
  final s = Stats();
  for (final h in houses) {
    for (final k in h.knocks) {
      if (since != null && k.at.isBefore(since)) continue;
      if (k.atDoor) {
        s.doors++;
        if (k.status == KnockStatus.notHome) s.notHome++;
        if (k.status.isTalk) s.talks++;
      }
      if (k.status == KnockStatus.appointment) s.appts++;
      s.byStatus[k.status] = (s.byStatus[k.status] ?? 0) + 1;
    }
    final l = h.lead;
    if (l != null && (since == null || !h.updatedAt.isBefore(since))) s.leads++;
  }
  s.time = timeWithin(shifts, since);
  s.shifts = shiftsWithin(shifts, since).length;
  return s;
}

/// Every shift that overlaps the window, newest first.
List<Session> shiftsWithin(List<Session> all, DateTime? since) => all
    .where((s) => since == null || (s.end ?? DateTime.now()).isAfter(since))
    .toList()
  ..sort((a, b) => b.start.compareTo(a.start));

/// Time on the clock inside the window, clipping shifts that straddle it.
Duration timeWithin(List<Session> all, DateTime? since) {
  var total = Duration.zero;
  for (final s in all) {
    final end = s.countedEnd;
    final from = (since == null || s.start.isAfter(since)) ? s.start : since;
    if (end.isAfter(from)) total += end.difference(from);
  }
  return total;
}

/// A rep's (or the whole team's) houses and shifts, read from the cloud for
/// a manager's Home view.
class RepData {
  final List<House> houses;
  final List<Session> shifts;
  const RepData(this.houses, this.shifts);
  Stats stats(DateTime? since) => computeStats(houses, shifts, since);
}

class _Undo {
  final String id;
  final House? prev;
  final bool counted;
  _Undo(this.id, this.prev, this.counted);
}

/// All app data. Saved on the phone for now; this is the one class to swap
/// for Firestore later (same House JSON).
class Store extends ChangeNotifier {
  /// Before accounts, everything lived under this one key. Now each account
  /// gets '$_legacyKey.<uid>', so a second person signing in on the same
  /// phone never sees (or uploads under their name) the first person's doors.
  static const _legacyKey = 'porchlight.v1';
  String? _key;
  String? _account;
  SharedPreferences? _prefs;

  /// A shift longer than this is treated as a forgotten clock-out, until a
  /// manager saves its real times (then it counts in full).
  static const maxShift = Duration(hours: 12);

  final Map<String, House> houses = {};
  Session? session;
  final List<Session> sessions = [];

  /// This person's shifts the cloud still shows as open but that are too old
  /// to be "on the clock now" (a clock-out that never happened or never
  /// uploaded). The clock card asks them when they stopped. Not saved.
  final List<Session> forgotten = [];
  bool satellite = false;

  /// House id -> the updatedAt last uploaded, so a backfill only sends what
  /// changed. Shifts are keyed by start time.
  final Map<String, int> _synced = {};
  final Set<int> _syncedShifts = {};

  /// Zones drawn by a manager. Cached here so they show offline; the cloud
  /// copy is the real one.
  final Map<String, Territory> territories = {};
  bool showZones = true;
  double? camLat, camLng, camZoom;
  _Undo? _undo;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
  }

  /// Points the store at one account's saved data (null = signed out). Called
  /// by the auth gate on every sign-in change.
  Future<void> useAccount(String? uid) async {
    _prefs ??= await SharedPreferences.getInstance();
    if (uid == _account) return;
    _clear();
    _account = uid;
    _key = uid == null ? null : '$_legacyKey.$uid';
    if (uid != null) {
      var raw = _prefs!.getString(_key!);
      if (raw == null) {
        // Doors logged before storage was per account go to whoever signs in
        // first on this phone, which is the person who logged them.
        raw = _prefs!.getString(_legacyKey);
        if (raw != null) {
          await _prefs!.setString(_key!, raw);
          await _prefs!.remove(_legacyKey);
        }
      }
      if (raw != null) _parse(raw);
    }
    notifyListeners();
  }

  /// Forgets one account's data on the phone. Used after deleting the
  /// account; the cloud copy is handled separately. Takes the uid because by
  /// then the auth gate may already have switched the store to signed out.
  Future<void> wipe(String uid) async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.remove('$_legacyKey.$uid');
    if (_account == uid) {
      _clear();
      _account = null;
      _key = null;
      notifyListeners();
    }
  }

  void _clear() {
    houses.clear();
    session = null;
    sessions.clear();
    forgotten.clear();
    satellite = false;
    _synced.clear();
    _syncedShifts.clear();
    territories.clear();
    showZones = true;
    camLat = camLng = camZoom = null;
    _undo = null;
  }

  void _parse(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      for (final e in (j['houses'] as List? ?? [])) {
        final h = House.fromJson(Map<String, dynamic>.from(e as Map));
        houses[h.id] = h;
      }
      if (j['session'] != null) session = Session.fromJson(Map<String, dynamic>.from(j['session'] as Map));
      for (final e in (j['sessions'] as List? ?? [])) {
        sessions.add(Session.fromJson(Map<String, dynamic>.from(e as Map)));
      }
      satellite = j['satellite'] == true;
      for (final e in (j['zones'] as List? ?? [])) {
        final t = Territory.fromJson(Map<String, dynamic>.from(e as Map));
        territories[t.id] = t;
      }
      showZones = j['showZones'] != false;
      final sy = j['synced'];
      if (sy is Map) sy.forEach((k, v) => _synced['$k'] = (v as num).toInt());
      for (final e in (j['syncedShifts'] as List? ?? [])) {
        _syncedShifts.add((e as num).toInt());
      }
      final c = j['cam'];
      if (c is Map) {
        camLat = (c['lat'] as num).toDouble();
        camLng = (c['lng'] as num).toDouble();
        camZoom = (c['zoom'] as num).toDouble();
      }
    } catch (e) {
      debugPrint('Porchlight: could not read saved data: $e');
    }
  }

  void _save() {
    final key = _key;
    if (key == null) return;
    _prefs?.setString(
      key,
      jsonEncode({
        'houses': houses.values.map((h) => h.toJson()).toList(),
        'session': session?.toJson(),
        'sessions': sessions.map((e) => e.toJson()).toList(),
        'satellite': satellite,
        'zones': territories.values.map((t) => t.toJson()).toList(),
        'showZones': showZones,
        'synced': _synced,
        'syncedShifts': _syncedShifts.toList(),
        'cam': camLat == null ? null : {'lat': camLat, 'lng': camLng, 'zoom': camZoom},
      }),
    );
  }

  void touch() => notifyListeners();

  void saveCamera(double lat, double lng, double zoom) {
    camLat = lat;
    camLng = lng;
    camZoom = zoom;
    _save();
  }

  void setSatellite(bool v) {
    satellite = v;
    _save();
    notifyListeners();
  }

  static String newId() =>
      'h${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random().nextInt(1 << 20).toRadixString(36)}';

  /// Record a result for a house (new or existing). [atDoor] = a real knock.
  House log(House h, KnockStatus s, {bool atDoor = true, void Function(House h)? apply}) {
    final existed = h.id.isNotEmpty && houses.containsKey(h.id);
    final prev = existed ? houses[h.id]!.copy() : null;
    if (h.id.isEmpty) h.id = newId();
    final now = DateTime.now();
    h.status = s;
    h.updatedAt = now;
    h.knocks.add(Knock(s, now, atDoor));
    if (h.knocks.length > 40) h.knocks.removeRange(0, h.knocks.length - 40);
    apply?.call(h);
    houses[h.id] = h;
    final counted = atDoor && session != null;
    if (counted) session!.doors++;
    _undo = _Undo(h.id, prev, counted);
    _save();
    notifyListeners();
    _push(h);
    return h;
  }

  bool undo() {
    final u = _undo;
    if (u == null) return false;
    _undo = null;
    if (u.prev != null) {
      houses[u.id] = u.prev!;
      _push(u.prev!);
    } else {
      houses.remove(u.id);
      _pushDelete(u.id);
    }
    if (u.counted && session != null && session!.doors > 0) session!.doors--;
    _save();
    notifyListeners();
    return true;
  }

  /// Save edits (address, notes) without logging a knock.
  void save(House h) {
    if (houses.containsKey(h.id)) {
      h.updatedAt = DateTime.now();
      _save();
      _push(h);
    }
    notifyListeners();
  }

  void delete(String id) {
    houses.remove(id);
    _pushDelete(id);
    _save();
    notifyListeners();
  }

  void startSession({String jobId = '', String jobName = ''}) {
    if (session != null) return;
    session = Session(DateTime.now(), jobId: jobId, jobName: jobName);
    _save();
    notifyListeners();
    _pushShift(session!);
  }

  /// Clocks out, files the shift in the timesheet, and returns it. [at]: an
  /// earlier clock-out time, for "I forgot to clock out" (never later than
  /// now, never before the clock-in).
  Session? stopSession({DateTime? at}) {
    final s = session;
    if (s == null) return null;
    final now = DateTime.now();
    s.end = at == null || at.isAfter(now) ? now : (at.isBefore(s.start) ? s.start : at);
    sessions.add(s);
    if (sessions.length > 400) sessions.removeRange(0, sessions.length - 400);
    session = null;
    _save();
    notifyListeners();
    _pushShift(s);
    return s;
  }

  List<Session> get _allShifts => [...sessions, if (session != null) session!];

  /// Every shift that overlaps the window, newest first.
  List<Session> shiftsIn(DateTime? since) => shiftsWithin(_allShifts, since);

  /// Time on the clock inside the window, clipping shifts that straddle it.
  Duration timeIn(DateTime? since) => timeWithin(_allShifts, since);

  Stats stats(DateTime? since) => computeStats(houses.values, _allShifts, since);

  /// Nearest logged house number on the same street, as a hint when the
  /// map has no number for a pin.
  String? guessNumber(House h) {
    House? best;
    double bestD = double.infinity;
    for (final x in houses.values) {
      if (x.id == h.id || x.street.isEmpty || x.street != h.street) continue;
      if (!RegExp(r'^\d+$').hasMatch(x.number)) continue;
      final d = _dist(x.lat, x.lng, h.lat, h.lng);
      if (d < bestD) {
        bestD = d;
        best = x;
      }
    }
    return best?.number;
  }

  /// The logged house nearest this point, if one is within [radius] metres.
  /// Used so tapping the same house twice reopens it instead of dropping a
  /// second pin with a differently-interpolated address.
  House? nearestHouse(double lat, double lng, {double radius = 18}) {
    House? best;
    var bestD = radius;
    for (final x in houses.values) {
      final d = _dist(x.lat, x.lng, lat, lng);
      if (d <= bestD) {
        bestD = d;
        best = x;
      }
    }
    return best;
  }

  /// Metres between two points.
  static double metres(double a1, double o1, double a2, double o2) => _dist(a1, o1, a2, o2);

  static double _dist(double a1, double o1, double a2, double o2) {
    const r = pi / 180;
    final dl = (a2 - a1) * r, dn = (o2 - o1) * r;
    final x = pow(sin(dl / 2), 2) + cos(a1 * r) * cos(a2 * r) * pow(sin(dn / 2), 2);
    return 2 * 6371e3 * asin(sqrt(x));
  }

  /// Knock numbers as shareable plain text. This is the Home export: activity,
  /// not people. Lead details go out through the Leads CSV.
  String report(DateTime? since, String label) => reportFor(stats(since), label);

  static String reportFor(Stats s, String label) {
    final b = StringBuffer()
      ..writeln('Porchlight - $label')
      ..writeln('')
      ..writeln('Doors knocked      ${s.doors}')
      ..writeln('Not home           ${s.notHome}')
      ..writeln('Conversations      ${s.talks}')
      ..writeln('Appointments       ${s.appts}')
      ..writeln('Leads              ${s.leads}')
      ..writeln('')
      ..writeln('On the clock       ${_dur(s.time)}')
      ..writeln('Shifts             ${s.shifts}');
    if (s.time.inMinutes > 0) b.writeln('Doors / hour       ${s.doorsPerHour.toStringAsFixed(1)}');
    if (s.doors > 0) b.writeln('Contact rate       ${(s.contactRate * 100).round()}%');
    if (s.appts > 0) b.writeln('Doors / appt       ${s.doorsPerAppt.round()}');
    final byStatus = s.byStatus.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (byStatus.isNotEmpty) {
      b..writeln('')..writeln('Results');
      for (final e in byStatus) {
        b.writeln('  ${e.key.label.padRight(17)}${e.value}');
      }
    }
    return b.toString();
  }

  static String _dur(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60;
    return h <= 0 ? '${m}m' : '${h}h ${m}m';
  }

  // ---------- cloud ----------
  //
  // The phone stays the source of truth for a rep's own doors; every change is
  // also written up to orgs/{org}/houses so a manager can see it. Writes are
  // fire-and-forget: Firestore queues them offline and a failure never blocks
  // the rep at the door.

  CollectionReference<Map<String, dynamic>>? _col(String name) {
    final org = team.orgId;
    return org == null ? null : FirebaseFirestore.instance.collection('orgs').doc(org).collection(name);
  }

  Future<void> _push(House h) async {
    final col = _col('houses');
    if (col == null) return; // not on a team: nothing to upload to
    final uid = Auth.instance.user?.uid;
    if (uid == null) return;
    final ref = col.doc(h.id);
    final body = {'updatedBy': uid, 'updatedAt': FieldValue.serverTimestamp(), 'data': h.toJson()};
    final full = {...body, 'repId': uid, 'createdAt': FieldValue.serverTimestamp()};
    // First upload creates the doc; after that only the changing fields go,
    // because repId and createdAt are frozen by the rules. If this phone's
    // record of what it uploaded is wrong (reinstall), the other shape works.
    final known = _synced.containsKey(h.id);
    try {
      await (known ? ref.set(body, SetOptions(merge: true)) : ref.set(full));
    } catch (_) {
      try {
        await (known ? ref.set(full) : ref.set(body, SetOptions(merge: true)));
      } catch (e) {
        debugPrint('Porchlight: upload ${h.id} failed $e');
        return;
      }
    }
    _synced[h.id] = h.updatedAt.millisecondsSinceEpoch;
    _save();
  }

  Future<void> _pushDelete(String id) async {
    _synced.remove(id);
    try {
      await _col('houses')?.doc(id).delete();
    } catch (e) {
      debugPrint('Porchlight: delete $id failed $e');
    }
  }

  Future<void> _pushShift(Session s) async {
    final col = _col('sessions');
    final uid = Auth.instance.user?.uid;
    if (col == null || uid == null) return;
    try {
      // A shift read from the cloud keeps its doc even if a manager moved its
      // start, so the clock-out lands on the shift that is actually open.
      await col.doc(s.docId ?? '${uid}_${s.start.millisecondsSinceEpoch}').set({
        'repId': uid,
        'start': Timestamp.fromDate(s.start),
        'end': s.end == null ? null : Timestamp.fromDate(s.end!),
        'doors': s.doors,
        if (s.jobId.isNotEmpty) 'jobId': s.jobId,
        if (s.jobName.isNotEmpty) 'jobName': s.jobName,
      });
      if (s.end != null) {
        _syncedShifts.add(s.start.millisecondsSinceEpoch);
        _save();
      }
    } catch (e) {
      // The rules refuse a shift that starts more than a few minutes before
      // it is first uploaded (no back-filling hours), so an old one failing
      // here is expected.
      debugPrint('Porchlight: shift upload failed $e');
    }
  }

  // ---------- zones ----------

  void setShowZones(bool v) {
    showZones = v;
    _save();
    notifyListeners();
  }

  /// Manager only (the rules enforce it). Saves locally first so the map
  /// updates at once.
  Future<String?> saveTerritory(Territory t) async {
    territories[t.id] = t;
    _save();
    notifyListeners();
    final col = _col('territories');
    if (col == null) return 'Join a team to share zones.';
    try {
      await col.doc(t.id).set({
        ...t.toJson(),
        'updatedBy': Auth.instance.user?.uid ?? '',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: zone save failed $e');
      return 'Saved on this phone, but the team could not get it.';
    }
  }

  Future<void> deleteTerritory(String id) async {
    territories.remove(id);
    _save();
    notifyListeners();
    try {
      await _col('territories')?.doc(id).delete();
    } catch (e) {
      debugPrint('Porchlight: zone delete failed $e');
    }
  }

  /// Replaces the cached zones with the team's.
  Future<void> pullTerritories() async {
    final col = _col('territories');
    if (col == null) return;
    try {
      final q = await col.get();
      territories
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Territory.fromJson({...d.data(), 'id': d.id}))));
      _save();
      notifyListeners();
    } catch (e) {
      debugPrint('Porchlight: zone pull failed $e');
    }
  }

  static String newZoneId() => 'z${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// Uploads anything changed since the last sync. Called once the team is
  /// known, so doors logged before sign-in or while offline catch up.
  Future<void> syncUp() async {
    if (team.orgId == null) return;
    await pullTerritories();
    await pullMine();
    // Clock-outs that never reached the cloud go up first, so syncClock
    // doesn't find the shift still open and clock the person back in.
    for (final s in sessions.toList()) {
      if (!_syncedShifts.contains(s.start.millisecondsSinceEpoch)) await _pushShift(s);
    }
    await syncClock();
    for (final h in houses.values.toList()) {
      if (_synced[h.id] != h.updatedAt.millisecondsSinceEpoch) await _push(h);
    }
  }

  /// This phone's finished copy of a shift the cloud still shows as open,
  /// matched by the doc's start (ms): a clock-out that didn't upload.
  Session? _closedLocally(int startMs) {
    for (final x in sessions) {
      if (x.end != null && (x.start.millisecondsSinceEpoch == startMs || x.key == startMs)) return x;
    }
    return null;
  }

  /// Brings this rep's own doors and shifts down from the cloud, so a
  /// reinstall or a new phone still shows their pins. A cloud copy wins only
  /// when it is newer than the phone's, so nothing logged offline is lost.
  Future<void> pullMine() async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return;
    final RepData d;
    try {
      d = await fetchRep(uid);
    } catch (e) {
      debugPrint('Porchlight: pull failed $e');
      return;
    }
    var changed = false;
    for (final h in d.houses) {
      final local = houses[h.id];
      if (local == null || h.updatedAt.isAfter(local.updatedAt)) {
        houses[h.id] = h;
        changed = true;
      }
      // Mark the cloud's version as uploaded. If the phone's copy is newer,
      // the mismatch makes syncUp send it next.
      _synced[h.id] = h.updatedAt.millisecondsSinceEpoch;
    }
    if (_applyShifts(d.shifts)) changed = true;
    if (changed) sessions.sort((a, b) => a.start.compareTo(b.start));
    _save();
    if (changed) notifyListeners();
  }

  /// Brings the phone's timesheet in line with the cloud's: shifts from other
  /// devices come in, and a manager's corrections (moved times, deleted
  /// shifts) replace the phone's copy. True when anything changed.
  bool _applyShifts(List<Session> cloud) {
    var changed = false;
    final keys = <int>{};
    for (final s in cloud) {
      final k = s.key;
      keys
        ..add(k)
        ..add(s.start.millisecondsSinceEpoch);
      _syncedShifts
        ..add(k)
        ..add(s.start.millisecondsSinceEpoch);
      // The open shift, if any, is this device's `session` (see syncClock).
      if (s.end == null) continue;
      final i = sessions.indexWhere((x) => x.start.millisecondsSinceEpoch == k);
      if (i >= 0) {
        final x = sessions[i];
        if (x.start != s.start || x.end != s.end) {
          sessions[i] = s;
          changed = true;
        }
        continue;
      }
      if (sessions.any((x) => x.start == s.start)) continue;
      sessions.add(s);
      changed = true;
    }
    // Uploaded once, now gone from the cloud: a manager deleted it.
    final before = sessions.length;
    sessions.removeWhere((x) =>
        x.end != null && _syncedShifts.contains(x.start.millisecondsSinceEpoch) && !keys.contains(x.start.millisecondsSinceEpoch));
    if (sessions.length != before) changed = true;
    if (changed) sessions.sort((a, b) => a.start.compareTo(b.start));
    return changed;
  }

  /// Keeps the clock the same on every device: clocked in on the phone shows
  /// as clocked in on the computer, and clocking out on one closes it on the
  /// other. Cheap: one doc read, or one small query.
  Future<void> syncClock() async {
    try {
      final sc = _col('sessions');
      if (sc == null) return;
      final uid = Auth.instance.user?.uid;
      if (uid == null) return;
      final s = session;
      if (s != null) {
        // Adopted from the cloud, but this phone already clocked it out (the
        // clock-out never uploaded): drop the running copy and resend it.
        final done = _closedLocally(s.key);
        if (done != null) {
          session = null;
          _save();
          notifyListeners();
          await _pushShift(done);
          return;
        }
        final d = await sc.doc(s.docId ?? '${uid}_${s.start.millisecondsSinceEpoch}').get();
        if (!d.exists && session == s) {
          // Not in the cloud. Just clocked in: the upload hasn't landed, so
          // send it again. Older: a manager deleted the shift, so it's off.
          if (DateTime.now().difference(s.start) < const Duration(minutes: 9)) {
            await _pushShift(s);
          } else {
            session = null;
            _save();
            notifyListeners();
          }
          return;
        }
        final end = d.data()?['end'];
        if (end is! Timestamp || session != s) return;
        // Clocked out somewhere else (or a manager closed it).
        s.end = end.toDate();
        sessions.add(s);
        _syncedShifts.add(s.start.millisecondsSinceEpoch);
        session = null;
        _save();
        notifyListeners();
        return;
      }
      final q = await sc.where('repId', isEqualTo: uid).where('end', isNull: true).get();
      Session? open;
      final stale = <Session>[];
      for (final d in q.docs) {
        final st = d.data()['start'];
        if (st is! Timestamp) continue;
        final t = st.toDate();
        // Clocked out on this phone, the clock-out just didn't upload: send
        // it again instead of clocking them back in.
        final mine = _closedLocally(t.millisecondsSinceEpoch);
        if (mine != null) {
          mine.docId ??= d.id;
          await _pushShift(mine);
          continue;
        }
        // A shift left open for days is a forgotten clock-out, not "on now".
        // It still needs an end, or payroll sees it as open forever.
        if (DateTime.now().difference(t) > Store.maxShift * 2) {
          stale.add(Session(t, doors: (d.data()['doors'] as num? ?? 0).toInt(), docId: d.id,
              jobId: d.data()['jobId'] as String? ?? '', jobName: d.data()['jobName'] as String? ?? ''));
          continue;
        }
        if (open == null || t.isAfter(open.start)) {
          open = Session(t, doors: (d.data()['doors'] as num? ?? 0).toInt(), docId: d.id,
              jobId: d.data()['jobId'] as String? ?? '', jobName: d.data()['jobName'] as String? ?? '');
        }
      }
      stale.sort((a, b) => a.start.compareTo(b.start));
      final staleChanged = stale.map((x) => x.docId).join() != forgotten.map((x) => x.docId).join();
      if (staleChanged) {
        forgotten
          ..clear()
          ..addAll(stale);
      }
      if (open != null && session == null) {
        session = open;
        _save();
        notifyListeners();
      } else if (staleChanged) {
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Porchlight: clock sync failed $e');
    }
  }

  /// Closes one of this person's own [forgotten] shifts at [end] (between its
  /// start and now). The rules let a rep end their own shift, never move its
  /// start.
  Future<String?> closeForgotten(Session s, DateTime end) async {
    final sc = _col('sessions');
    final uid = Auth.instance.user?.uid;
    if (sc == null || uid == null || s.docId == null) return 'Join a team first.';
    if (end.isBefore(s.start)) return 'Clock-out has to be after clock-in.';
    if (end.isAfter(DateTime.now())) return "Clock-out can't be in the future.";
    try {
      await sc.doc(s.docId).set({
        'repId': uid,
        'start': Timestamp.fromDate(s.start),
        'end': Timestamp.fromDate(end),
        'doors': s.doors,
      });
      s.end = end;
      forgotten.removeWhere((x) => x.docId == s.docId);
      _syncedShifts.add(s.key);
      if (!sessions.any((x) => x.key == s.key)) sessions.add(s);
      sessions.sort((a, b) => a.start.compareTo(b.start));
      _save();
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: close forgotten shift failed $e');
      return 'Could not save the clock-out. Check your connection.';
    }
  }

  /// Managers: correct a shift, or add one someone forgot to clock. [docId]
  /// null adds a new one. The rules let only a manager do this, and stamp
  /// who did it on the shift.
  Future<String?> saveShift({
    required String repId,
    String? docId,
    required DateTime start,
    required DateTime end,
    int doors = 0,
    String jobId = '',
    String jobName = '',
  }) async {
    final sc = _col('sessions');
    final uid = Auth.instance.user?.uid;
    if (sc == null || uid == null) return 'Join a team first.';
    if (!end.isAfter(start)) return 'Clock-out has to be after clock-in.';
    if (end.isAfter(DateTime.now())) return "Clock-out can't be in the future.";
    try {
      await sc.doc(docId ?? '${repId}_${start.millisecondsSinceEpoch}').set({
        'repId': repId,
        'start': Timestamp.fromDate(start),
        'end': Timestamp.fromDate(end),
        'doors': doors,
        if (jobId.isNotEmpty) 'jobId': jobId,
        if (jobName.isNotEmpty) 'jobName': jobName,
        'editedBy': uid,
        'editedAt': FieldValue.serverTimestamp(),
      });
      if (repId == uid) await pullMine();
      return null;
    } catch (e) {
      debugPrint('Porchlight: save shift failed $e');
      return 'Could not save the shift. Only a manager can change hours.';
    }
  }

  Future<String?> deleteShift(String docId) async {
    final sc = _col('sessions');
    if (sc == null) return 'Join a team first.';
    try {
      await sc.doc(docId).delete();
      if (docId.startsWith('${Auth.instance.user?.uid}_')) await pullMine();
      return null;
    } catch (e) {
      return 'Could not delete the shift. Only a manager can.';
    }
  }

  /// Manager only: one rep's houses and shifts, or the whole team's when
  /// [repId] is null.
  Future<RepData> fetchRep(String? repId) async {
    final hc = _col('houses'), sc = _col('sessions');
    if (hc == null || sc == null) return const RepData([], []);
    Query<Map<String, dynamic>> hq = hc, sq = sc;
    if (repId != null) {
      hq = hq.where('repId', isEqualTo: repId);
      sq = sq.where('repId', isEqualTo: repId);
    }
    final hs = await hq.get();
    final ss = await sq.get();
    final outH = <House>[];
    for (final d in hs.docs) {
      try {
        outH.add(House.fromJson(Map<String, dynamic>.from(d.data()['data'] as Map)));
      } catch (_) {}
    }
    final outS = <Session>[];
    for (final d in ss.docs) {
      final j = d.data();
      final start = j['start'];
      if (start is! Timestamp) continue;
      outS.add(Session(
        start.toDate(),
        end: (j['end'] as Timestamp?)?.toDate(),
        doors: (j['doors'] as num? ?? 0).toInt(),
        docId: d.id,
        editedBy: j['editedBy'] as String? ?? '',
        jobId: j['jobId'] as String? ?? '',
        jobName: j['jobName'] as String? ?? '',
      ));
    }
    return RepData(outH, outS);
  }

  /// Managers and the bookkeeper: everyone's shifts, by person. Shifts only,
  /// no doors, so it works for the bookkeeper too (they cannot read pins).
  Future<Map<String, List<Session>>> fetchTimesheets() async {
    final sc = _col('sessions');
    if (sc == null) return const {};
    final ss = await sc.get();
    final out = <String, List<Session>>{};
    for (final d in ss.docs) {
      final j = d.data();
      final start = j['start'];
      final rep = j['repId'];
      if (start is! Timestamp || rep is! String) continue;
      out.putIfAbsent(rep, () => []).add(Session(
            start.toDate(),
            end: (j['end'] as Timestamp?)?.toDate(),
            doors: (j['doors'] as num? ?? 0).toInt(),
            jobId: j['jobId'] as String? ?? '',
            jobName: j['jobName'] as String? ?? '',
            docId: d.id,
            editedBy: j['editedBy'] as String? ?? '',
          ));
    }
    for (final l in out.values) {
      l.sort((a, b) => a.start.compareTo(b.start));
    }
    return out;
  }

  /// CSV of everyone worth following up on. [only] filters to the rows the
  /// Leads tab is showing.
  String csv({bool Function(House)? only}) {
    String q(Object? v) => '"${(v ?? '').toString().replaceAll('"', '""')}"';
    final rows = <String>[
      [
        'Address', 'City', 'Status', 'First', 'Last', 'Phone', 'Email', 'Appointment',
        'Decision makers', 'Call back', 'Call back note', 'Notes', 'Lead notes', 'Knocks',
        'Last update', 'Lat', 'Lng'
      ].map(q).join(','),
    ];
    for (final h in houses.values) {
      if (only != null && !only(h)) continue;
      final l = h.lead;
      rows.add([
        h.address, h.city, h.status.label, l?.first, l?.last, l?.phone, l?.email,
        l?.apptAt?.toIso8601String(), l?.deciders, h.callbackAt?.toIso8601String(), h.callbackNote,
        h.note, l?.notes, h.doorKnocks, h.updatedAt.toIso8601String(), h.lat, h.lng,
      ].map(q).join(','));
    }
    return rows.join('\n');
  }
}

final store = Store();
