import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme.dart';
import 'company_calendar.dart' show CalEntry;

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// The pieces of [e] on each day it covers. Multi-day jobs are the same hours
/// each work day (start time for 8 h), ending on the last day.
List<(DateTime, DateTime, DateTime)> daySegments(CalEntry e) {
  final first = _day(e.start), last = _day(e.end.subtract(const Duration(seconds: 1)));
  if (!last.isAfter(first)) return [(first, e.start, e.end)];
  final out = <(DateTime, DateTime, DateTime)>[];
  for (var d = first; !d.isAfter(last); d = DateTime(d.year, d.month, d.day + 1)) {
    final from = DateTime(d.year, d.month, d.day, e.start.hour, e.start.minute);
    var to = from.add(const Duration(hours: 8));
    if (to.isAfter(e.end)) to = e.end;
    if (to.isAfter(from)) out.add((d, from, to));
  }
  return out;
}

Map<DateTime, List<(CalEntry, DateTime, DateTime)>> byDay(List<CalEntry> list) {
  final m = <DateTime, List<(CalEntry, DateTime, DateTime)>>{};
  for (final e in list) {
    for (final (d, from, to) in daySegments(e)) {
      m.putIfAbsent(d, () => []).add((e, from, to));
    }
  }
  for (final l in m.values) {
    l.sort((a, b) => a.$2.compareTo(b.$2));
  }
  return m;
}

String _short(DateTime t) => DateFormat(t.minute == 0 ? 'ha' : 'h:mma').format(t).toLowerCase().replaceAll('m', '');

/// A month: weeks as rows, each day with its events.
class MonthGrid extends StatelessWidget {
  final DateTime month;
  final List<CalEntry> entries;
  final void Function(CalEntry) onTap;
  final void Function(DateTime) onDay;
  const MonthGrid({super.key, required this.month, required this.entries, required this.onTap, required this.onDay});

  @override
  Widget build(BuildContext context) {
    final days = byDay(entries);
    final first = DateTime(month.year, month.month, 1);
    final start = first.subtract(Duration(days: first.weekday % 7)); // Sunday first
    final last = DateTime(month.year, month.month + 1, 0);
    final weeks = ((last.difference(start).inDays + 1) / 7).ceil();
    final today = _day(DateTime.now());
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 700;
      final perCell = wide ? 3 : 2;
      return Column(children: [
        Row(children: [
          for (final w in const ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(wide ? w : w[0],
                    textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontWeight: FontWeight.w700, fontSize: 12)),
              ),
            ),
        ]),
        Expanded(
          child: Column(children: [
            for (var w = 0; w < weeks; w++)
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(child: _cell(DateTime(start.year, start.month, start.day + w * 7 + i), days, today, perCell, wide)),
                ]),
              ),
          ]),
        ),
      ]);
    });
  }

  Widget _cell(DateTime d, Map<DateTime, List<(CalEntry, DateTime, DateTime)>> days, DateTime today, int perCell, bool wide) {
    final list = days[d] ?? const [];
    final inMonth = d.month == month.month;
    final isToday = d == today;
    return InkWell(
      onTap: () => onDay(d),
      child: Container(
        decoration: BoxDecoration(
          color: inMonth ? Colors.white : const Color(0xFFF8F9FB),
          border: Border.all(color: C.line, width: .5),
        ),
        padding: const EdgeInsets.all(3),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(color: isToday ? C.blue : null, borderRadius: BorderRadius.circular(10)),
            child: Text('${d.day}',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: isToday ? Colors.white : (inMonth ? C.ink : C.muted))),
          ),
          const SizedBox(height: 2),
          for (final (e, from, _) in list.take(perCell))
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Material(
                color: e.color.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => onTap(e),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    child: Text(
                      wide ? '${_short(from)} ${e.title}' : e.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: e.color,
                          decoration: e.status == 'cancelled' ? TextDecoration.lineThrough : null),
                    ),
                  ),
                ),
              ),
            ),
          if (list.length > perCell)
            Text('+${list.length - perCell} more', style: const TextStyle(fontSize: 11, color: C.ink2, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}

/// A week (or one day): hours down the side, events as blocks.
class WeekGrid extends StatefulWidget {
  final DateTime first;
  final int days;
  final List<CalEntry> entries;
  final void Function(CalEntry) onTap;
  const WeekGrid({super.key, required this.first, this.days = 7, required this.entries, required this.onTap});
  @override
  State<WeekGrid> createState() => _WeekGridState();
}

class _WeekGridState extends State<WeekGrid> {
  static const hourH = 52.0, gutter = 52.0;
  final scroll = ScrollController(initialScrollOffset: 7 * hourH);

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final days = byDay(widget.entries);
    final cols = [for (var i = 0; i < widget.days; i++) DateTime(widget.first.year, widget.first.month, widget.first.day + i)];
    final today = _day(DateTime.now());
    return Column(children: [
      Row(children: [
        const SizedBox(width: gutter),
        for (final d in cols)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(children: [
                Text(DateFormat('EEE').format(d).toUpperCase(),
                    style: TextStyle(fontSize: 11, color: d == today ? C.blue : C.muted, fontWeight: FontWeight.w700)),
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: d == today ? C.blue : null, shape: BoxShape.circle),
                  child: Text('${d.day}',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: d == today ? Colors.white : C.ink)),
                ),
              ]),
            ),
          ),
      ]),
      const Divider(height: 1),
      Expanded(
        child: SingleChildScrollView(
          controller: scroll,
          child: SizedBox(
            height: 24 * hourH,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: gutter,
                child: Stack(children: [
                  for (var h = 1; h < 24; h++)
                    Positioned(
                      top: h * hourH - 7,
                      right: 6,
                      child: Text(DateFormat('h a').format(DateTime(2000, 1, 1, h)), style: const TextStyle(fontSize: 11, color: C.muted)),
                    ),
                ]),
              ),
              for (final d in cols) Expanded(child: _column(d, days[d] ?? const [], d == today)),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _column(DateTime d, List<(CalEntry, DateTime, DateTime)> list, bool isToday) {
    // Overlapping events side by side: each takes the first free lane.
    final lanes = <DateTime>[];
    final placed = <(CalEntry, DateTime, DateTime, int)>[];
    for (final (e, from, to) in list) {
      var lane = lanes.indexWhere((end) => !end.isAfter(from));
      if (lane < 0) {
        lanes.add(to);
        lane = lanes.length - 1;
      } else {
        lanes[lane] = to;
      }
      placed.add((e, from, to, lane));
    }
    final n = max(1, lanes.length);
    final now = DateTime.now();
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth / n;
      double y(DateTime t) => (t.hour + t.minute / 60) * hourH;
      return Container(
        decoration: BoxDecoration(
            color: isToday ? const Color(0xFFF5F8FF) : null, border: const Border(left: BorderSide(color: C.line, width: .5))),
        child: Stack(children: [
          for (var h = 1; h < 24; h++)
            Positioned(top: h * hourH, left: 0, right: 0, child: const Divider(height: 1, color: Color(0xFFEEF0F3))),
          if (isToday) Positioned(top: y(now), left: 0, right: 0, child: Container(height: 2, color: C.red)),
          for (final (e, from, to, lane) in placed)
            Positioned(
              top: y(from),
              height: max(20, y(to) - y(from)) - 2,
              left: lane * w + 1,
              width: w - 3,
              child: Material(
                color: e.color.withValues(alpha: .16),
                borderRadius: BorderRadius.circular(6),
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => widget.onTap(e),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(5, 3, 4, 2),
                    decoration:
                        BoxDecoration(border: Border(left: BorderSide(color: e.color, width: 3)), borderRadius: BorderRadius.circular(6)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(e.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: e.color)),
                      if (y(to) - y(from) > 34)
                        Text('${_short(from)}–${_short(to)} · ${e.kindLabel}',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: C.ink2)),
                      if (y(to) - y(from) > 52 && e.address.isNotEmpty)
                        Text(e.address, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: C.muted)),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      );
    });
  }
}
