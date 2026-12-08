import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crm/crm.dart';
import '../crm/customer_screen.dart';
import '../team.dart';
import '../theme.dart';
import 'calendar_grid.dart';

/// One thing on the company calendar (orgs/{org}/calendar, kept by the
/// functions from every appointment and job).
class CalEntry {
  final String id, kind, title, address, status, customerId;
  final DateTime start, end;
  final List<String> people;
  final bool seasonal;
  CalEntry.fromDoc(this.id, Map<String, dynamic> j)
      : kind = j['kind'] as String? ?? '',
        title = j['title'] as String? ?? '',
        address = j['address'] as String? ?? '',
        status = j['status'] as String? ?? '',
        customerId = j['customerId'] as String? ?? '',
        start = (j['start'] as Timestamp?)?.toDate() ?? DateTime.now(),
        end = (j['end'] as Timestamp?)?.toDate() ?? DateTime.now(),
        people = [for (final p in (j['people'] as List? ?? const [])) '$p'],
        seasonal = j['seasonal'] == true;

  String get kindLabel => switch (kind) {
        'appointment' => 'Quote appointment',
        'takedown' => 'Take-down',
        _ => seasonal ? 'Seasonal install' : 'Install',
      };

  Color get color => switch (kind) {
        'appointment' => const Color(0xFF0B5CFF),
        'takedown' => const Color(0xFF8B5CF6),
        _ => const Color(0xFFEA580C),
      };

  String? get statusLabel => switch (status) {
        'sold' => 'Sold',
        'noSale' => 'No sale',
        'noShow' => 'No show',
        'done' => 'Done',
        _ => null,
      };
}

/// Everything on the company's calendar, for everyone: quote appointments,
/// installs and take-downs, by day.
class CompanyCalendar extends StatefulWidget {
  const CompanyCalendar({super.key});
  @override
  State<CompanyCalendar> createState() => _CompanyCalendarState();
}

class _CompanyCalendarState extends State<CompanyCalendar> {
  static const _kinds = ['All', 'Appointments', 'Installs', 'Take-downs'];
  static const _modes = ['Month', 'Week', 'Day', 'List'];
  int kind = 0;
  int? mode; // set from the screen width the first time: Month on a computer, List on a phone
  bool past = false;
  DateTime focus = DateTime.now();
  late final DateTime _from = DateTime.now().subtract(const Duration(days: 120));
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream = FirebaseFirestore.instance
      .collection('orgs/${team.orgId}/calendar')
      .where('start', isGreaterThanOrEqualTo: Timestamp.fromDate(_from))
      .orderBy('start')
      .limit(2000)
      .snapshots();

  DateTime get _weekStart {
    final d = DateTime(focus.year, focus.month, focus.day);
    return d.subtract(Duration(days: d.weekday % 7));
  }

  void _step(int dir) => setState(() {
        focus = switch (mode) {
          0 => DateTime(focus.year, focus.month + dir, 1),
          1 => focus.add(Duration(days: 7 * dir)),
          _ => focus.add(Duration(days: dir)),
        };
      });

  String get _title {
    switch (mode) {
      case 0:
        return DateFormat('MMMM y').format(focus);
      case 1:
        final a = _weekStart, b = a.add(const Duration(days: 6));
        return a.month == b.month
            ? '${DateFormat('MMM d').format(a)} – ${b.day}, ${b.year}'
            : '${DateFormat('MMM d').format(a)} – ${DateFormat('MMM d, y').format(b)}';
      default:
        return DateFormat('EEEE, MMM d, y').format(focus);
    }
  }

  Widget _toolbar(bool wide) {
    final modes = SegmentedButton<int>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: [for (final (i, m) in _modes.indexed) ButtonSegment(value: i, label: Text(m))],
      selected: {mode!},
      onSelectionChanged: (x) => setState(() => mode = x.first),
    );
    final kinds = Wrap(spacing: 6, children: [
      for (final (i, k) in _kinds.indexed)
        ChoiceChip(visualDensity: VisualDensity.compact, label: Text(k), selected: kind == i, onSelected: (_) => setState(() => kind = i)),
    ]);
    final nav = Row(children: [
      OutlinedButton(onPressed: () => setState(() => focus = DateTime.now()), child: const Text('Today')),
      if (mode != 3) ...[
        IconButton(tooltip: 'Back', onPressed: () => _step(-1), icon: const Icon(Icons.chevron_left_rounded)),
        IconButton(tooltip: 'Forward', onPressed: () => _step(1), icon: const Icon(Icons.chevron_right_rounded)),
        Expanded(child: Text(_title, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      ],
    ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: wide
          ? Row(children: [Expanded(child: nav), kinds, const SizedBox(width: 12), modes])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SingleChildScrollView(scrollDirection: Axis.horizontal, child: modes),
              const SizedBox(height: 4),
              nav,
              SingleChildScrollView(scrollDirection: Axis.horizontal, child: kinds),
            ]),
    );
  }

  @override
  void initState() {
    super.initState();
    // The first time anyone opens it, the server fills it from what is booked.
    FirebaseFunctions.instance.httpsCallable('companyCalendar').call<Object?>({'org': team.orgId, 'op': 'ensure'}).ignore();
  }

  bool _keep(CalEntry e) => switch (kind) {
        1 => e.kind == 'appointment',
        2 => e.kind == 'install',
        3 => e.kind == 'takedown',
        _ => true,
      };

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 800;
        mode ??= wide ? 0 : 3;
        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _stream,
          builder: (context, snap) {
            if (snap.hasError) {
              return const Center(
                  child:
                      Padding(padding: EdgeInsets.all(24), child: Text('Could not load the calendar.', style: TextStyle(color: C.muted))));
            }
            if (!snap.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
            final all = [for (final d in snap.data!.docs) CalEntry.fromDoc(d.id, d.data())].where(_keep).toList();
            final day0 = DateTime(focus.year, focus.month, focus.day);
            return Column(children: [
              _toolbar(wide),
              Expanded(
                child: switch (mode) {
                  0 => Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: MonthGrid(
                        month: focus,
                        entries: all,
                        onTap: (e) => _sheet(context, e),
                        onDay: (d) => setState(() {
                          focus = d;
                          mode = 2;
                        }),
                      ),
                    ),
                  1 => WeekGrid(key: ValueKey(_weekStart), first: _weekStart, entries: all, onTap: (e) => _sheet(context, e)),
                  2 => WeekGrid(key: ValueKey(day0), first: day0, days: 1, entries: all, onTap: (e) => _sheet(context, e)),
                  _ => _list(context, all),
                },
              ),
            ]);
          },
        );
      });

  Widget _list(BuildContext context, List<CalEntry> all) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final shown = past ? all : all.where((e) => !e.end.isBefore(today)).toList();
    final hidden = all.length - shown.length;
    final byDay = <DateTime, List<CalEntry>>{};
    for (final e in shown) {
      byDay.putIfAbsent(DateTime(e.start.year, e.start.month, e.start.day), () => []).add(e);
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
      if (hidden > 0 || past)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => past = !past),
            icon: Icon(past ? Icons.expand_less_rounded : Icons.history_rounded, size: 18),
            label: Text(past ? 'Hide the past' : 'Show earlier ($hidden)'),
          ),
        ),
      if (byDay.isEmpty)
        const Padding(
            padding: EdgeInsets.only(top: 40), child: Center(child: Text('Nothing on the calendar.', style: TextStyle(color: C.muted)))),
      for (final MapEntry(key: day, value: list) in byDay.entries) ...[
        Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 6),
          child: Text(
            '${day == today ? 'Today · ' : day == today.add(const Duration(days: 1)) ? 'Tomorrow · ' : ''}${DateFormat('EEEE, MMM d').format(day)}',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: day == today ? C.blue : C.ink),
          ),
        ),
        for (final e in list) _row(context, e),
      ],
    ]);
  }

  Widget _row(BuildContext context, CalEntry e) {
    final t = DateFormat('h:mm a');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _sheet(context, e),
          child: Container(
            decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                    width: 5,
                    decoration: BoxDecoration(color: e.color, borderRadius: const BorderRadius.horizontal(left: Radius.circular(12)))),
                SizedBox(
                  width: 78,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(t.format(e.start), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      Text(t.format(e.end), style: const TextStyle(color: C.muted, fontSize: 12)),
                    ]),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 10, 12, 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Text(e.kindLabel.toUpperCase(),
                            style: TextStyle(color: e.color, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .5)),
                        if (e.statusLabel case final s?) ...[
                          const SizedBox(width: 6),
                          Text('· $s', style: const TextStyle(color: C.muted, fontSize: 11, fontWeight: FontWeight.w700)),
                        ],
                      ]),
                      Text(e.title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
                      if (e.address.isNotEmpty)
                        Text(e.address, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.ink2, fontSize: 13)),
                      if (e.people.isNotEmpty) Text(e.people.join(' · '), style: const TextStyle(color: C.muted, fontSize: 12.5)),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  void _sheet(BuildContext context, CalEntry e) {
    final c = crm.customers[e.customerId];
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(e.kindLabel.toUpperCase(), style: TextStyle(color: e.color, fontWeight: FontWeight.w800, fontSize: 12, letterSpacing: .6)),
            Text(e.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text('${DateFormat('EEEE, MMM d · h:mm a').format(e.start)} to ${DateFormat('h:mm a').format(e.end)}'),
            if (e.statusLabel case final s?) Text(s, style: const TextStyle(color: C.ink2)),
            for (final p in e.people) Text(p, style: const TextStyle(color: C.ink2)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              if (e.address.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(e.address)}'),
                      mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.directions_outlined),
                  label: const Text('Directions'),
                ),
              // Only people who work this customer have them in their list.
              if (c != null)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: c.id)));
                  },
                  icon: const Icon(Icons.person_outline_rounded),
                  label: const Text('Open customer'),
                ),
            ]),
          ]),
        ),
      ),
    );
  }
}
