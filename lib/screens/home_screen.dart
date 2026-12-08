import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../auth.dart';
import '../models.dart';
import '../notify.dart';
import '../schedule.dart';
import '../store.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'account_screen.dart';
import 'calendar_screen.dart';
import 'up_next.dart';

class HomeScreen extends StatefulWidget {
  final void Function(House) onOpen;
  const HomeScreen({super.key, required this.onOpen});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Span span = Span.today;
  Timer? _tick;

  // Manager team filter. The selection is team.viewingRepId, shared with the
  // eye button on the Team tab; this holds whatever was fetched for it.
  RepData? _remote;
  String? _remoteFor;
  bool _loading = false;
  String? _loadError;

  /// Someone other than me is selected, so the numbers come from the cloud.
  String? get _viewing {
    final v = team.isManager ? team.viewingRepId : null;
    return v == Auth.instance.user?.uid ? null : v;
  }

  Future<void> _fetch({bool force = false}) async {
    final v = _viewing;
    if (v == null || (!force && _remoteFor == v)) return;
    _remoteFor = v;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final d = await store.fetchRep(v == Team.everyone ? null : v);
      if (!mounted || _remoteFor != v) return;
      setState(() {
        _remote = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || _remoteFor != v) return;
      setState(() {
        _remote = null;
        _loading = false;
        _loadError = 'Could not load their numbers. Pull down to try again.';
      });
    }
  }

  Future<void> _pickRep() async {
    final me = Auth.instance.user?.uid;
    final picked = await showAppSheet<String>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
      builder: (ctx) {
        Widget row(String id, String title, String sub, {IconData? icon}) {
          final on = id == me ? _viewing == null : team.viewingRepId == id;
          return ListTile(
            onTap: () => Navigator.pop(ctx, id),
            leading: CircleAvatar(
              backgroundColor: C.blue2,
              child: icon != null
                  ? Icon(icon, color: C.blue, size: 20)
                  : Text(title.isEmpty ? '?' : title.characters.first.toUpperCase(),
                      style: const TextStyle(fontWeight: FontWeight.w800, color: C.blue)),
            ),
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(sub, style: const TextStyle(fontSize: 13, color: C.ink2)),
            trailing: on ? const Icon(Icons.check_rounded, color: C.blue) : null,
          );
        }

        return SafeArea(
          child: ListView(shrinkWrap: true, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 18, 16, 6),
              child: Text('Show stats for', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            ),
            row(me ?? '', 'Me', 'My own doors on this phone', icon: Icons.person_outline_rounded),
            row(Team.everyone, 'Whole team', 'Everyone added together', icon: Icons.groups_outlined),
            const Divider(height: 1, color: C.line),
            for (final m in team.roster.where((m) => m.uid != me))
              row(m.uid, m.name.isEmpty ? 'Unnamed' : m.name,
                  [m.rolesLabel, if (!m.active) 'Inactive'].join('  ·  ')),
          ]),
        );
      },
    );
    if (picked == null || !mounted) return;
    team.viewRep(picked == me ? null : picked);
  }

  @override
  void initState() {
    super.initState();
    // Time on the clock keeps counting while this screen is open.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && store.session != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  DateTime? get _since => span.since;

  /// Knock numbers as plain text, for dropping into a message. Lead details
  /// live in the Leads export, not here.
  Future<void> _shareNumbers() async {
    final m = ScaffoldMessenger.of(context);
    final r = _remote;
    final label = _viewing == null ? span.label : '${team.spyName}, ${span.label}';
    final text = (_viewing != null && r != null)
        ? Store.reportFor(r.stats(_since), label)
        : store.report(_since, span.label);
    try {
      await Share.share(text, subject: 'Porchlight - $label');
    } catch (_) {
      snack(m, 'Could not share right now.');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([store, team, schedule]),
        builder: (context, _) {
          final viewing = _viewing;
          if (viewing != null && _remoteFor != viewing) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _fetch();
            });
          }
          if (viewing == null) _remoteFor = null;
          final remote = viewing == null ? null : _remote;
          final local = viewing == null;
          final houses = local ? store.houses.values : (remote?.houses ?? const <House>[]);
          final s = local ? store.stats(_since) : (remote?.stats(_since) ?? Stats());
          final shifts =
              local ? store.shiftsIn(_since) : shiftsWithin(remote?.shifts ?? const [], _since);
          final keys = [...knockable, KnockStatus.appointment, KnockStatus.customer]
              .where((k) => (s.byStatus[k] ?? 0) > 0)
              .toList();
          final maxN = s.byStatus.values.fold<int>(1, max);
          final cutoff = DateTime.now().subtract(const Duration(hours: 1));
          // A call back with no time set is a loose end, not a plan: it drops
          // off this list 48h after it was logged.
          final stale = DateTime.now().subtract(const Duration(hours: 48));
          final up = houses
              .where((h) =>
                  (h.status == KnockStatus.callback &&
                      (h.callbackAt != null || h.updatedAt.isAfter(stale))) ||
                  (h.status == KnockStatus.appointment && h.lead?.apptAt != null && h.lead!.apptAt!.isAfter(cutoff)))
              .toList()
            ..sort((a, b) => _when(a).compareTo(_when(b)));
          // Closers log few doors of their own; their day is the calendar.
          final closing = schedule.upcoming(mineOnly: true).where((a) => a.mineToClose).toList();

          return Column(children: [
            Container(
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  if (team.isManager)
                    IconButton(
                      onPressed: _pickRep,
                      tooltip: 'Show a team member',
                      icon: Icon(Icons.filter_list_rounded,
                          color: viewing != null ? C.blue : const Color(0xFF3D4B5F)),
                    )
                  else
                    const SizedBox(width: 48),
                  const SizedBox(width: 48, child: AccountButton()),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Image.asset('assets/brand/porchlight_mark.png', height: 30),
                        const SizedBox(width: 8),
                        Image.asset('assets/brand/porchlight_wordmark.png', height: 20),
                      ]),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: notify,
                    builder: (context, _) => IconButton(
                      onPressed: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => const InboxScreen())),
                      tooltip: 'Inbox',
                      icon: Badge(
                        isLabelVisible: notify.unread > 0,
                        label: Text('${notify.unread > 99 ? '99+' : notify.unread}'),
                        backgroundColor: C.red,
                        child: const Icon(Icons.notifications_none_rounded, color: Color(0xFF3D4B5F)),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _shareNumbers,
                    tooltip: 'Share these numbers',
                    icon: const Icon(Icons.ios_share_rounded, color: Color(0xFF3D4B5F)),
                  ),
                ]),
              ),
            ),
            if (viewing != null)
              Container(
                width: double.infinity,
                color: C.blue2,
                padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                child: Row(children: [
                  const Icon(Icons.visibility_outlined, size: 18, color: C.blue),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Stats for ${team.spyName}',
                        style: const TextStyle(fontWeight: FontWeight.w700, color: C.blue)),
                  ),
                  TextButton(
                    onPressed: () => team.viewRep(null),
                    child: const Text('Back to mine', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ]),
              ),
            if (viewing != null && _loading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  if (_viewing != null) await _fetch(force: true);
                },
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                if (viewing == null) UpNextCard(onOpenHouse: widget.onOpen),
                if (viewing != null && _loadError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(_loadError!,
                        style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
                  ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final sp in Span.values) ...[
                      PillChip(sp.label, on: span == sp, onTap: () => setState(() => span = sp)),
                      const SizedBox(width: 8),
                    ],
                  ]),
                ),
                const SizedBox(height: 14),
                Row(children: [
                  _card('${s.doors}', 'Doors Knocked'),
                  const SizedBox(width: 10),
                  _card('${s.notHome}', 'Not Home'),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  _card('${s.talks}', 'Conversations'),
                  const SizedBox(width: 10),
                  _card('${s.appts}', 'Appointments'),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  _card(fmtDur(s.time), 'On the Clock',
                      sub: (local ? store.session != null : shifts.any((x) => x.running))
                          ? 'Clocked in now'
                          : null),
                  const SizedBox(width: 10),
                  _card(s.time.inMinutes == 0 ? '-' : s.doorsPerHour.toStringAsFixed(1), 'Doors / Hour'),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  _card(s.doors == 0 ? '-' : '${(s.contactRate * 100).round()}%', 'Contact Rate'),
                  const SizedBox(width: 10),
                  _card(s.appts == 0 ? '-' : s.doorsPerAppt.round().toString(), 'Doors / Appointment'),
                ]),
                if (s.shifts > 0) ...[
                  _section('Shifts'),
                  _box(Column(children: [
                    for (var i = 0; i < shifts.length && i < 10; i++) _shiftRow(shifts[i], i > 0),
                  ])),
                ],
                _section('Lead Generation'),
                keys.isEmpty
                    ? _box(EmptyState(!local
                        ? (_loading ? 'Loading...' : 'No doors in this range yet.')
                        : span == Span.today
                        ? 'No doors today yet.\nOpen the map and clock in.'
                        : 'No doors in this range yet.'))
                    : _box(Column(children: [
                        for (var i = 0; i < keys.length; i++) _bar(keys[i], s.byStatus[keys[i]]!, maxN, i > 0),
                      ])),
                if (local && closing.isNotEmpty) ...[
                  _section("Appointments you're closing"),
                  _box(
                    Column(children: [
                      for (var i = 0; i < closing.length && i < 20; i++) _closeRow(closing[i], i > 0),
                    ]),
                    pad: EdgeInsets.zero,
                  ),
                ],
                _section('Coming Up'),
                up.isEmpty
                    ? _box(const EmptyState('Appointments and call backs show up here.'))
                    : _box(
                        Column(children: [
                          for (var i = 0; i < up.length && i < 20; i++) _upRow(up[i], i > 0, open: local)
                        ]),
                        pad: EdgeInsets.zero,
                      ),
              ]),
              ),
            ),
          ]);
        },
      );

  DateTime _when(House h) => h.status == KnockStatus.callback
      ? (h.callbackAt ?? DateTime(9999))
      : (h.lead?.apptAt ?? DateTime(9999));

  Widget _card(String value, String label, {String? sub}) => Expanded(
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value,
                  style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, height: 1.05)),
            ),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 14, color: C.ink2, fontWeight: FontWeight.w500)),
            if (sub != null)
              Text(sub, style: const TextStyle(fontSize: 12, color: C.blue, fontWeight: FontWeight.w600)),
          ]),
        ),
      );

  Widget _shiftRow(Session sh, bool divider) => Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(border: divider ? const Border(top: BorderSide(color: C.line)) : null),
        child: Row(children: [
          Expanded(
            child: Text(
              '${fmtDay(sh.start)}  ${fmtTime(sh.start)}'
              '${sh.running ? ' - now' : ' - ${fmtTime(sh.end!)}'}',
              style: const TextStyle(fontSize: 14),
            ),
          ),
          Text('${sh.doors} doors  ·  ${fmtDur(sh.length)}',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: sh.running ? C.blue : C.ink2)),
        ]),
      );

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(top: 26, bottom: 10),
        child: Text(t, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      );

  Widget _box(Widget child, {EdgeInsets pad = const EdgeInsets.symmetric(horizontal: 14, vertical: 4)}) => Container(
        padding: pad,
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: child,
      );

  Widget _bar(KnockStatus k, int n, int maxN, bool divider) => Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(border: divider ? const Border(top: BorderSide(color: C.line)) : null),
        child: Row(children: [
          SizedBox(width: 118, child: Text(k.label, style: const TextStyle(fontSize: 14))),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: n / maxN,
                minHeight: 8,
                backgroundColor: C.field,
                color: k.color,
              ),
            ),
          ),
          SizedBox(
            width: 34,
            child: Text('$n', textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
      );

  Widget _closeRow(Appt a, bool divider) => InkWell(
        onTap: () => showAppt(context, a, onOpen: widget.onOpen),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(border: divider ? const Border(top: BorderSide(color: C.line)) : null),
          child: Row(children: [
            const DotPin(color: C.blue),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.details.customer.isEmpty ? 'Customer' : a.details.customer, style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 2),
                Text([fmtWhen(a.startAt), if (a.details.address.isNotEmpty) a.details.address].join('  ·  '),
                    style: const TextStyle(fontSize: 14, color: C.ink2)),
              ]),
            ),
          ]),
        ),
      );

  /// [open] is off for another rep's houses: they are not on this phone's
  /// map, so there is nothing to jump to.
  Widget _upRow(House h, bool divider, {bool open = true}) {
    final isCb = h.status == KnockStatus.callback;
    final name = h.lead?.name ?? '';
    final when = isCb
        ? 'Call back ${h.callbackAt != null ? fmtWhen(h.callbackAt!) : '(no time set)'}'
        : fmtWhen(h.lead!.apptAt!);
    return InkWell(
      onTap: open ? () => widget.onOpen(h) : null,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(border: divider ? const Border(top: BorderSide(color: C.line)) : null),
        child: Row(children: [
          DotPin(color: h.status.color),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.isNotEmpty ? name : h.address, style: const TextStyle(fontSize: 16)),
              const SizedBox(height: 2),
              Text(name.isNotEmpty ? '$when  ·  ${h.address}' : when,
                  style: const TextStyle(fontSize: 14, color: C.ink2)),
            ]),
          ),
        ]),
      ),
    );
  }
}
