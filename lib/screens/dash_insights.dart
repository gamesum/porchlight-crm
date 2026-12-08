import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../crm/customer.dart';
import '../crm/desk.dart';
import '../crm/invoice.dart';
import '../crm/quote.dart';
import '../crm/sales.dart';
import '../theme.dart';

/// QuoteIQ-style insight tiles for the dashboard. The numbers are pure
/// functions of quotes / invoices / customers so they can be tested.

/// Categorical palette, fixed order (dataviz reference palette, light mode).
/// Past eight, categories fold into "Other".
const seriesColors = [
  Color(0xFF2A78D6), Color(0xFFEB6834), Color(0xFF1BAF7A), Color(0xFFEDA100),
  Color(0xFFE87BA4), Color(0xFF008300), Color(0xFF4A3AA7), Color(0xFFE34948),
];
const otherColor = Color(0xFF9A9AA2);

class Insights {
  final DateTime now;
  final List<Quote> quotes;
  final List<Invoice> invoices;
  final List<Customer> customers;
  Insights({required this.now, required this.quotes, required this.invoices, required this.customers});

  DateTime get yearStart => DateTime(now.year);
  DateTime get monthStart => DateTime(now.year, now.month);
  DateTime get last30 => now.subtract(const Duration(days: 30));

  Iterable<Quote> _won(DateTime from) => quotes.where((q) =>
      q.status == QuoteStatus.approved && q.chosenOption != null && q.approvedAt != null && !q.approvedAt!.isBefore(from));

  /// Approved-quote value per month of this year (index 0 = January).
  List<int> salesByMonth() {
    final out = List.filled(12, 0);
    for (final q in _won(yearStart)) {
      out[q.approvedAt!.month - 1] += q.total(q.chosenOption!);
    }
    return out;
  }

  int salesSince(DateTime from) => _won(from).fold(0, (s, q) => s + q.total(q.chosenOption!));

  int? avgTicket(DateTime from) {
    final w = _won(from).toList();
    return w.isEmpty ? null : (w.fold(0, (s, q) => s + q.total(q.chosenOption!)) / w.length).round();
  }

  /// Approved / (approved + declined), decided since [from].
  double? closeRatio(DateTime from) {
    final won = _won(from).length;
    final lost = quotes.where((q) => q.status == QuoteStatus.declined && !q.updatedAt.isBefore(from)).length;
    return won + lost == 0 ? null : won / (won + lost);
  }

  /// Line value by item name in quotes approved since [from] (chosen option
  /// lines plus ticked add-ons, before tax and discounts), biggest first.
  List<(String, int)> salesByService(DateTime from) {
    final m = <String, int>{};
    for (final q in _won(from)) {
      for (final l in [
        ...q.chosenOption!.lines,
        for (final i in {...q.picked}) if (i >= 0 && i < q.addons.length) q.addons[i],
      ]) {
        final k = l.name.trim().isEmpty ? 'Other' : l.name.trim();
        m[k] = (m[k] ?? 0) + l.total;
      }
    }
    return m.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => b.$2.compareTo(a.$2));
  }

  /// Where the money from quotes approved since [from] stands: collected,
  /// owed on jobs already installed, and owed on jobs not installed yet.
  /// Payments come from the quote's invoices (void ones left out).
  ({int paid, int servicedOwed, int notServiced}) salesStatus(DateTime from) {
    final stage = {for (final c in customers) c.id: c.stage};
    var paid = 0, serviced = 0, waiting = 0;
    for (final q in _won(from)) {
      final value = q.total(q.chosenOption!);
      final got = invoices
          .where((i) => i.status != InvoiceStatus.void_ &&
              (i.quoteId == q.id || (i.quoteId.isEmpty && i.customerId == q.customerId)))
          .fold(0, (s, i) => s + i.paid);
      final p = min(got, value);
      paid += p;
      if (stage[q.customerId] == Stage.installed) {
        serviced += value - p;
      } else {
        waiting += value - p;
      }
    }
    return (paid: paid, servicedOwed: serviced, notServiced: waiting);
  }

  /// New customers since [from] by source, biggest first.
  List<(String, int)> leadsBySource(DateTime from) {
    final m = <String, int>{};
    for (final c in customers.where((c) => !c.createdAt.isBefore(from))) {
      m[sourceLabel(c.channel)] = (m[sourceLabel(c.channel)] ?? 0) + 1;
    }
    return m.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => b.$2.compareTo(a.$2));
  }

  int get openEstimates => quotes.where((q) => q.status == QuoteStatus.sent).length;
  int acceptedSince(DateTime from) => _won(from).length;
  List<Invoice> get unpaid => invoices.where((i) => i.status == InvoiceStatus.sent && i.balance > 0).toList();
}

/// Folds a ranked list to at most eight slices plus "Other".
List<(String, int, Color)> slices(List<(String, int)> ranked) {
  final out = <(String, int, Color)>[];
  var other = 0;
  for (var i = 0; i < ranked.length; i++) {
    if (i < seriesColors.length - (ranked.length > seriesColors.length ? 1 : 0)) {
      out.add((ranked[i].$1, ranked[i].$2, seriesColors[i]));
    } else {
      other += ranked[i].$2;
    }
  }
  if (other > 0) out.add(('Other', other, otherColor));
  return out;
}

// ---------------------------------------------------------------- widgets

/// Big number with a caption and an optional second line.
class BigStat extends StatelessWidget {
  final String value, caption, sub;
  final Color color;
  const BigStat(this.value, this.caption, {super.key, this.sub = '', this.color = C.ink});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(value, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: color)),
        ),
        Text(caption, style: const TextStyle(fontSize: 13, color: C.ink2)),
        if (sub.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(sub, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: C.ink2)),
        ],
      ]);
}

/// Twelve monthly bars, one hue, baseline-anchored, tooltip per bar.
class MonthBars extends StatelessWidget {
  final List<int> cents; // 12
  final int currentMonth; // 1-12
  const MonthBars({super.key, required this.cents, required this.currentMonth});

  @override
  Widget build(BuildContext context) {
    final top = cents.fold(0, max);
    const h = 150.0;
    final months = DateFormat.MMM();
    return Column(children: [
      SizedBox(
        height: h + 4,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var m = 0; m < 12; m++)
            Expanded(
              child: Tooltip(
                message: '${months.format(DateTime(2000, m + 1))}: ${money(cents[m])}',
                child: Container(
                  // Hit target taller than the bar.
                  height: h + 4,
                  alignment: Alignment.bottomCenter,
                  color: Colors.transparent,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  // Bars grow from the baseline, left to right.
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: top == 0 ? 0 : max(cents[m] == 0 ? 0.0 : 3.0, h * cents[m] / top)),
                    duration: Duration(milliseconds: 500 + 40 * m),
                    curve: Curves.easeOutCubic,
                    builder: (_, v, __) => Container(
                      height: v,
                      decoration: BoxDecoration(
                        color: m + 1 == currentMonth ? seriesColors[0] : seriesColors[0].withValues(alpha: 0.55),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
      const Divider(height: 1, color: C.line),
      const SizedBox(height: 4),
      Row(children: [
        for (var m = 0; m < 12; m++)
          Expanded(
            child: Text(months.format(DateTime(2000, m + 1)),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5, color: C.ink2)),
          ),
      ]),
    ]);
  }
}

/// Donut with a total in the middle and a legend carrying every value
/// (identity is never color-alone).
class Donut extends StatelessWidget {
  final List<(String, int, Color)> parts;
  final String Function(int) fmt;
  final String centerLabel;
  const Donut({super.key, required this.parts, required this.fmt, this.centerLabel = 'Total'});

  @override
  Widget build(BuildContext context) {
    final total = parts.fold(0, (s, p) => s + p.$2);
    final ring = SizedBox(
      width: 150,
      height: 150,
      child: Stack(alignment: Alignment.center, children: [
        // The ring sweeps in clockwise.
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 900),
          curve: Curves.easeOutCubic,
          builder: (_, t, __) => CustomPaint(size: const Size(150, 150), painter: _DonutPainter(parts, t)),
        ),
        Column(mainAxisSize: MainAxisSize.min, children: [
          FittedBox(child: Text(fmt(total), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          Text(centerLabel, style: const TextStyle(fontSize: 12, color: C.ink2)),
        ]),
      ]),
    );
    final legend = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      for (final p in parts)
        Tooltip(
          message: '${p.$1}: ${fmt(p.$2)} (${total == 0 ? 0 : (p.$2 * 100 / total).round()}%)',
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Container(width: 12, height: 12, decoration: BoxDecoration(color: p.$3, borderRadius: BorderRadius.circular(3))),
              const SizedBox(width: 8),
              Expanded(child: cellText(p.$1)),
              Text(fmt(p.$2), style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              SizedBox(
                width: 46,
                child: Text('${total == 0 ? 0 : (p.$2 * 100 / total).round()}%',
                    textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, color: C.ink2)),
              ),
            ]),
          ),
        ),
    ]);
    return LayoutBuilder(
      builder: (_, b) => b.maxWidth < 380
          ? Column(children: [ring, const SizedBox(height: 12), legend])
          : Row(children: [ring, const SizedBox(width: 20), Expanded(child: legend)]),
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<(String, int, Color)> parts;
  final double t; // 0..1 of the sweep drawn
  _DonutPainter(this.parts, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final total = parts.fold(0, (s, p) => s + p.$2);
    const stroke = 22.0;
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    if (total == 0) {
      canvas.drawArc(rect, 0, 2 * pi, false, paint..color = C.line);
      return;
    }
    // A 2px surface gap between slices (in radians at the ring's radius).
    final gap = parts.length > 1 ? 2 / (rect.width / 2) : 0.0;
    var a = -pi / 2;
    for (final p in parts) {
      final sweep = 2 * pi * t * p.$2 / total;
      canvas.drawArc(rect, a + gap / 2, max(0.0, sweep - gap), false, paint..color = p.$3);
      a += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.parts != parts || old.t != t;
}

/// Outstanding invoices with Oldest / Newest / Amount sort and a search box.
class OutstandingList extends StatefulWidget {
  final List<Invoice> invoices;
  final void Function(Invoice) onOpen;
  const OutstandingList({super.key, required this.invoices, required this.onOpen});
  @override
  State<OutstandingList> createState() => _OutstandingListState();
}

class _OutstandingListState extends State<OutstandingList> {
  int sort = 0; // oldest, newest, amount
  String q = '';

  @override
  Widget build(BuildContext context) {
    final list = widget.invoices
        .where((i) => q.isEmpty || '${i.customerName} ${i.number}'.toLowerCase().contains(q.toLowerCase()))
        .toList()
      ..sort((a, b) => switch (sort) {
            0 => a.createdAt.compareTo(b.createdAt),
            1 => b.createdAt.compareTo(a.createdAt),
            _ => b.balance.compareTo(a.balance),
          });
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SegmentedButton<int>(
        segments: const [
          ButtonSegment(value: 0, label: Text('Oldest')),
          ButtonSegment(value: 1, label: Text('Newest')),
          ButtonSegment(value: 2, label: Text('Amount')),
        ],
        selected: {sort},
        showSelectedIcon: false,
        onSelectionChanged: (s) => setState(() => sort = s.first),
      ),
      const SizedBox(height: 8),
      SearchField(
        iconSize: 20,
        decoration: const InputDecoration(
          isDense: true,
          hintText: 'Search outstanding invoices',
        ),
        onChanged: (v) => setState(() => q = v.trim()),
      ),
      const SizedBox(height: 6),
      if (list.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text('Nothing outstanding.', style: TextStyle(color: C.muted)),
        ),
      for (final i in list.take(5))
        InkWell(
          onTap: () => widget.onOpen(i),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  cellText(i.customerName, bold: true),
                  cellText(
                      '${i.number} · ${DateFormat('MMM d').format(i.createdAt)}${sales.isOverdue(i) ? ' · overdue' : sales.clearingOn(i.id) > 0 ? ' · clearing' : ''}',
                      color: sales.isOverdue(i) ? C.red : C.ink2),
                ]),
              ),
              Text(money(i.balance), style: const TextStyle(fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
    ]);
  }
}
