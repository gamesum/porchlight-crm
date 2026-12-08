import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show CustomerScreen;
import 'desk.dart';
import 'invoice.dart';
import 'quote.dart';
import 'sales.dart';

/// Numbers for the owner: money in, close rate, where leads come from, and
/// how each rep is doing (doubles as the leaderboard). Everything is
/// computed from what the app already has loaded.
class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});
  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

enum _Range { month, lastMonth, last30, quarter, year, all }

extension on _Range {
  String get label => switch (this) {
        _Range.month => 'This month',
        _Range.lastMonth => 'Last month',
        _Range.last30 => 'Last 30 days',
        _Range.quarter => 'Last 90 days',
        _Range.year => 'This year',
        _Range.all => 'All time',
      };
  DateTime get start {
    final n = DateTime.now();
    return switch (this) {
      _Range.month => DateTime(n.year, n.month),
      _Range.lastMonth => DateTime(n.year, n.month - 1),
      _Range.last30 => n.subtract(const Duration(days: 30)),
      _Range.quarter => n.subtract(const Duration(days: 90)),
      _Range.year => DateTime(n.year),
      _Range.all => DateTime(2000),
    };
  }

  /// Where the period stops (only Last month stops before now).
  DateTime get end {
    final n = DateTime.now();
    return this == _Range.lastMonth ? DateTime(n.year, n.month) : DateTime(n.year + 100);
  }
}

/// One rep's line in the leaderboard.
class RepRow {
  final String name;
  int leads = 0, quotes = 0, won = 0, wonValue = 0;
  RepRow(this.name);
  int? get closeRate => quotes == 0 ? null : (won * 100 / quotes).round();
}

/// Pure numbers for a period, so they can be tested without Firebase.
class Report {
  final int collected, soldValue, sold, decided, quotesSent, newCustomers;
  final Map<String, (int, int)> sources; // source -> (customers, sold)
  final List<RepRow> reps;

  /// Leads ticked "Qualified lead" in the period, newest first.
  final List<Customer> qualified;
  const Report({
    required this.collected,
    required this.soldValue,
    required this.sold,
    required this.decided,
    required this.quotesSent,
    required this.newCustomers,
    required this.sources,
    required this.reps,
    this.qualified = const [],
  });

  int? get closeRate => decided == 0 ? null : (sold * 100 / decided).round();
  int? get avgDeal => sold == 0 ? null : (soldValue / sold).round();

  static Report build({
    required DateTime from,
    DateTime? to,
    required Iterable<Customer> customers,
    required Iterable<Quote> quotes,
    required Iterable<Invoice> invoices,
  }) {
    final until = to ?? DateTime(9999);
    bool inRange(DateTime? d) => d != null && !d.isBefore(from) && d.isBefore(until);
    final reps = <String, RepRow>{};
    RepRow rep(String id, String name) => reps.putIfAbsent(id.isEmpty ? '?' : id, () => RepRow(name.isEmpty ? 'Unknown' : name));

    final soldIds = <String>{};
    var sold = 0, soldValue = 0, decided = 0, sent = 0;
    for (final q in quotes) {
      if (inRange(q.sentAt)) {
        sent++;
        rep(q.ownerId, q.ownerName).quotes++;
      }
      if (q.status == QuoteStatus.approved && inRange(q.approvedAt) && q.chosenOption != null) {
        sold++;
        decided++;
        final v = q.total(q.chosenOption!);
        soldValue += v;
        soldIds.add(q.customerId);
        rep(q.ownerId, q.ownerName)
          ..won += 1
          ..wonValue += v;
      } else if (q.status == QuoteStatus.declined && inRange(q.updatedAt)) {
        decided++;
      }
    }

    final sources = <String, (int, int)>{};
    var fresh = 0;
    for (final c in customers) {
      if (!inRange(c.createdAt)) continue;
      fresh++;
      rep(c.ownerId, c.ownerName).leads++;
      final (n, s) = sources[c.channel] ?? (0, 0);
      sources[c.channel] = (n + 1, s + (soldIds.contains(c.id) || c.stage == Stage.sold || c.stage == Stage.installed ? 1 : 0));
    }

    final collected = invoices.expand((i) => i.payments).where((p) => inRange(p.at)).fold(0, (s, p) => s + p.amount);
    final list = reps.values.where((r) => r.leads + r.quotes + r.won > 0).toList()
      ..sort((a, b) => b.wonValue != a.wonValue ? b.wonValue.compareTo(a.wonValue) : b.leads.compareTo(a.leads));
    final qualified = customers.where((c) => c.qualified && inRange(c.qualifiedAt)).toList()
      ..sort((a, b) => b.qualifiedAt!.compareTo(a.qualifiedAt!));
    return Report(
      qualified: qualified,
      collected: collected,
      soldValue: soldValue,
      sold: sold,
      decided: decided,
      quotesSent: sent,
      newCustomers: fresh,
      sources: sources,
      reps: list,
    );
  }
}

class _ReportsScreenState extends State<ReportsScreen> {
  _Range range = _Range.month;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([crm, sales]),
        builder: (context, _) {
          final r = Report.build(
            from: range.start,
            to: range.end,
            customers: crm.customers.values,
            quotes: sales.quotes.values,
            invoices: sales.invoices.values,
          );
          final money_ = sales.allowed;
          return Material(
            color: deskBg,
            child: Column(children: [
              DeskHeader(
                title: 'Reports',
                subtitle: range.label,
                actions: [
                  PopupMenuButton<_Range>(
                    tooltip: 'Period',
                    onSelected: (x) => setState(() => range = x),
                    itemBuilder: (_) => [for (final x in _Range.values) PopupMenuItem(value: x, child: Text(x.label))],
                    child: IgnorePointer(child: DeskButton(range.label, Icons.date_range_rounded, onPressed: () {})),
                  ),
                ],
              ),
              Expanded(
                child: ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    if (money_) _tile('Collected', money(r.collected), 'Payments recorded'),
                    if (money_) _tile('Sold', money(r.soldValue), '${r.sold} approved quote${r.sold == 1 ? '' : 's'}'),
                    _tile('Close rate', r.closeRate == null ? '-' : '${r.closeRate}%', '${r.sold} of ${r.decided} decided'),
                    if (money_) _tile('Average job', r.avgDeal == null ? '-' : money(r.avgDeal!), 'Per approved quote'),
                    _tile('Quotes sent', '${r.quotesSent}', ''),
                    _tile('New customers', '${r.newCustomers}', ''),
                    _tile('Qualified leads', '${r.qualified.length}', 'Marked qualified in this period'),
                  ]),
                  const SizedBox(height: 22),
                  LayoutBuilder(builder: (context, box) {
                    final wide = box.maxWidth > 1000;
                    final a = _card('Where customers came from', _sources(r));
                    final b = _card('Reps', _reps(r, money_));
                    return wide
                        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(flex: 2, child: a),
                            const SizedBox(width: 16),
                            Expanded(flex: 3, child: b),
                          ])
                        : Column(children: [a, const SizedBox(height: 16), b]);
                  }),
                  const SizedBox(height: 16),
                  _card('Qualified leads', _qualified(r)),
                  const SizedBox(height: 16),
                ]),
              ),
            ]),
          );
        },
      );

  Widget _tile(String label, String value, String note) => Container(
        width: 210,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: C.ink2)),
          const SizedBox(height: 6),
          Text(value, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
          if (note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 12.5, color: C.muted)),
        ]),
      );

  Widget _card(String title, Widget child) => Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          child,
        ]),
      );

  /// One horizontal bar per source: customers, with how many bought.
  Widget _sources(Report r) {
    if (r.sources.isEmpty) return const Text('No new customers in this period.', style: TextStyle(color: C.ink2));
    final rows = r.sources.entries.toList()..sort((a, b) => b.value.$1.compareTo(a.value.$1));
    final top = rows.first.value.$1;
    return Column(children: [
      for (final e in rows)
        Tooltip(
          message: '${sourceLabel(e.key)}: ${e.value.$1} customers, ${e.value.$2} bought',
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              SizedBox(width: 110, child: Text(sourceLabel(e.key), style: const TextStyle(fontSize: 14))),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, b) => Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      height: 12,
                      width: (b.maxWidth * e.value.$1 / top).clamp(4, b.maxWidth),
                      decoration: const BoxDecoration(
                        color: C.blue,
                        borderRadius: BorderRadius.horizontal(right: Radius.circular(4)),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 92,
                child: Text('${e.value.$1}  ·  ${e.value.$2} sold',
                    textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, color: C.ink2)),
              ),
            ]),
          ),
        ),
    ]);
  }

  /// Who was marked qualified, for paying marketing: by channel, then each lead.
  Widget _qualified(Report r) {
    if (r.qualified.isEmpty) {
      return const Text('No leads marked qualified in this period. Tick "Qualified lead" on a customer.',
          style: TextStyle(color: C.ink2));
    }
    final by = <String, int>{};
    for (final c in r.qualified) {
      by[c.channel] = (by[c.channel] ?? 0) + 1;
    }
    final d = DateFormat('MMM d');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          [
            for (final e in by.entries) '${sourceLabel(e.key)}: ${e.value}',
            'Total: \$${r.qualified.fold(0, (s, c) => s + c.qualifiedAmount)}',
          ].join('   ·   '),
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      const Divider(color: C.line),
      for (final c in r.qualified)
        InkWell(
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: c.id))),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              SizedBox(width: 64, child: Text(d.format(c.qualifiedAt!), style: const TextStyle(color: C.muted))),
              Expanded(child: cellText(c.name, bold: true)),
              SizedBox(width: 110, child: Text(sourceLabel(c.channel), style: const TextStyle(fontSize: 13, color: C.ink2))),
              SizedBox(width: 70, child: Text('\$${c.qualifiedAmount}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
              SizedBox(
                width: 120,
                child: Text(c.qualifiedByName.isEmpty ? '' : 'by ${c.qualifiedByName}',
                    textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, color: C.muted)),
              ),
            ]),
          ),
        ),
    ]);
  }

  Widget _reps(Report r, bool showMoney) {
    if (r.reps.isEmpty) return const Text('Nothing in this period.', style: TextStyle(color: C.ink2));
    const head = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: C.ink2);
    Widget num(String s, {bool bold = false}) => Expanded(
          child: Text(s,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 14, fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
        );
    return Column(children: [
      Row(children: [
        const Expanded(flex: 2, child: Text('Rep', style: head)),
        const Expanded(child: Text('Customers', textAlign: TextAlign.right, style: head)),
        const Expanded(child: Text('Quotes', textAlign: TextAlign.right, style: head)),
        const Expanded(child: Text('Won', textAlign: TextAlign.right, style: head)),
        const Expanded(child: Text('Close', textAlign: TextAlign.right, style: head)),
        if (showMoney) const Expanded(child: Text('Sold', textAlign: TextAlign.right, style: head)),
      ]),
      const Divider(color: C.line),
      for (var i = 0; i < r.reps.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Expanded(
              flex: 2,
              child: Row(children: [
                SizedBox(width: 22, child: Text('${i + 1}', style: const TextStyle(color: C.muted, fontWeight: FontWeight.w700))),
                Expanded(child: cellText(r.reps[i].name, bold: true)),
              ]),
            ),
            num('${r.reps[i].leads}'),
            num('${r.reps[i].quotes}'),
            num('${r.reps[i].won}'),
            num(r.reps[i].closeRate == null ? '-' : '${r.reps[i].closeRate}%'),
            if (showMoney) num(money(r.reps[i].wonValue), bold: true),
          ]),
        ),
    ]);
  }
}
