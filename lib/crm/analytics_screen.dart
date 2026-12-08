import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'analytics_model.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show CustomerScreen;
import 'desk.dart';
import 'invoice.dart';
import 'jobs.dart';
import 'quote.dart';
import 'sales.dart';

// One color per thing, the same in every chart on the page (validated
// categorical order; values are always printed next to the marks).
const _cRevenue = Color(0xFF2A78D6);
const _cAds = Color(0xFFEB6834);
const _cProfit = Color(0xFF1BAF7A);
const _cMaterials = Color(0xFFEDA100);
const _cLabor = Color(0xFFE87BA4);
const _cCommission = Color(0xFF008300);
const _cComp = Color(0xFF6250D6);
const _series = [
  Color(0xFF2A78D6),
  Color(0xFFEB6834),
  Color(0xFF1BAF7A),
  Color(0xFFEDA100),
  Color(0xFFE87BA4),
  Color(0xFF008300)
];

const _good = Color(0xFF0CA30C), _warn = Color(0xFFFAB219), _bad = Color(0xFFD03B3B);
const _grid = Color(0xFFE1E0D9);

enum _Range { season, month, last30, last90, year, all }

extension on _Range {
  String get label => switch (this) {
        _Range.season => 'This season',
        _Range.month => 'This month',
        _Range.last30 => 'Last 30 days',
        _Range.last90 => 'Last 90 days',
        _Range.year => 'This year',
        _Range.all => 'All time',
      };

  DateTime get start {
    final n = DateTime.now();
    return switch (this) {
      // Seasons start September 1.
      _Range.season => DateTime(n.month >= 7 ? n.year : n.year - 1, 9, 1),
      _Range.month => DateTime(n.year, n.month),
      _Range.last30 => DateTime(n.year, n.month, n.day - 29),
      _Range.last90 => DateTime(n.year, n.month, n.day - 89),
      _Range.year => DateTime(n.year),
      _Range.all => DateTime(2000),
    };
  }
}

/// Every number that runs the business on one page: unit economics per
/// job, acquisition cost against lifetime value, the funnel, lead sources,
/// spending and cash. Managers only.
class AnalyticsScreen extends StatefulWidget {
  /// Draws these numbers instead of the live ones (tests and screenshots).
  final Analytics? preview;
  const AnalyticsScreen({super.key, this.preview});
  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  _Range range = _Range.season;

  /// Showing Jobs & crew instead of Sales.
  bool ops = false;
  AnSettings settings = AnSettings.defaults();
  bool settingsLoaded = false;

  DocumentReference<Map<String, dynamic>>? get _doc =>
      team.orgId == null ? null : FirebaseFirestore.instance.doc('orgs/${team.orgId}/analyticsSettings/main');

  @override
  void initState() {
    super.initState();
    if (widget.preview == null) _loadSettings();
  }

  /// Sees the Books (spending, overhead).
  bool get _keeper => widget.preview != null;

  Future<void> _loadSettings() async {
    final d = _doc;
    if (d == null) return;
    try {
      final j = (await d.get()).data();
      if (j != null) {
        final s = AnSettings.defaults();
        for (final k in AnSettings.numberKeys) {
          if (j[k] is num) s.setNumber(k, (j[k] as num).toDouble());
        }
        for (final k in AnSettings.dateKeys) {
          if (j.containsKey(k)) s.setDate(k, (j[k] as Timestamp?)?.toDate());
        }
        settings = s;
      }
    } catch (e) {
      debugPrint('Porchlight: analytics settings failed $e');
    }
    if (mounted) setState(() => settingsLoaded = true);
  }

  Future<void> _saveSettings(AnSettings s) async {
    final m = ScaffoldMessenger.of(context);
    setState(() => settings = s);
    try {
      await _doc?.set({
        ...s.numbers,
        for (final e in s.dates.entries) e.key: e.value == null ? null : Timestamp.fromDate(e.value!),
        'updatedBy': team.me?.uid ?? '',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      snack(m, 'Assumptions saved.');
    } catch (_) {
      snack(m, 'Could not save the assumptions. Check your connection.');
    }
  }

  static final _still = ChangeNotifier();

  // ---------- data

  static bool _isFeet(String unit) =>
      const {'ft', 'feet', 'foot', 'lf', 'linear ft', 'lin ft'}.contains(unit.trim().toLowerCase());

  Analytics _compute() {
    final leads = [
      for (final c in crm.customers.values)
        AnLead(
          id: c.id,
          name: c.name,
          channel: c.channel,
          stage: c.stage.name,
          createdAt: c.createdAt,
          qualified: c.qualified,
          qualifiedAt: c.qualifiedAt,
          qualifiedAmount: c.qualifiedAmount,
        ),
    ];
    final quotes = <AnQuote>[];
    for (final q in sales.quotes.values) {
      QuoteOption? opt = q.chosenOption;
      if (opt == null && q.options.isNotEmpty) {
        opt = q.options.reduce((a, b) => q.total(a) >= q.total(b) ? a : b);
      }
      final lines = opt?.lines ?? const <QuoteLine>[];
      final feet = lines.where((l) => _isFeet(l.unit)).fold(0.0, (t, l) => t + l.qty);
      final ctrl = lines.where((l) => l.name.toLowerCase().contains('controller')).fold(0.0, (t, l) => t + l.qty).round();
      quotes.add(AnQuote(
        id: q.id,
        customerId: q.customerId,
        status: q.status.name,
        sentAt: q.sentAt,
        approvedAt: q.status == QuoteStatus.approved ? (q.approvedAt ?? q.updatedAt) : null,
        decidedAt: q.updatedAt,
        total: opt == null ? 0 : q.total(opt),
        feet: feet,
        controllers: ctrl == 0 ? 1 : ctrl,
      ));
    }
    final minutes = <String, int>{};
    for (final j in jobs.jobs.values) {
      final h = jobs.hours[j.id];
      if (h != null && j.customerId.isNotEmpty) minutes[j.customerId] = (minutes[j.customerId] ?? 0) + h.minutes;
    }
    final txns = <AnTxn>[
    ];
    final invoices = sales.invoices.values.where((i) => i.status != InvoiceStatus.void_);
    return Analytics.compute(
      from: range.start,
      to: DateTime.now().add(const Duration(minutes: 1)),
      leads: leads,
      quotes: quotes,
      jobMinutes: minutes,
      txns: txns,
      payments: [
        for (final i in invoices)
          for (final p in i.payments) AnPayment(p.at, p.amount)
      ],
      outstanding: invoices.where((i) => i.status == InvoiceStatus.sent).fold(0, (t, i) => t + i.balance),
      settings: settings,
    );
  }

  // ---------- page

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.preview != null ? _still : Listenable.merge([crm, sales, jobs]),
        builder: (context, _) {
          if (widget.preview == null && !team.isManager) {
            return const Material(color: deskBg, child: Center(child: Text('Analytics is for managers.')));
          }
          final a = widget.preview ?? _compute();
          return Material(
            color: deskBg,
            child: Column(children: [
              DeskHeader(
                title: 'Analytics',
                subtitle:
                    '${range.label} · ${DateFormat('MMM d, y').format(a.from.year < 2001 ? DateTime(2026) : a.from)} to today',
                actions: [
                  PopupMenuButton<_Range>(
                    tooltip: 'Period',
                    onSelected: (x) => setState(() => range = x),
                    itemBuilder: (_) => [for (final x in _Range.values) PopupMenuItem(value: x, child: Text(x.label))],
                    child: IgnorePointer(child: DeskButton(range.label, Icons.date_range_rounded, onPressed: () {})),
                  ),
                  if (!ops) DeskButton('Assumptions', Icons.tune_rounded, onPressed: _editAssumptions),
                ],
              ),
              // Sales: unit economics from quotes and Assumptions. Jobs & crew:
              // what each install really took (ops_view.dart).
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  final wide = box.maxWidth > 1000;
                  final pad = box.maxWidth < 600 ? 14.0 : 28.0;
                  Widget pair(Widget x, Widget y) => wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: x),
                          const SizedBox(width: 16),
                          Expanded(child: y),
                        ])
                      : Column(children: [x, const SizedBox(height: 16), y]);
                  return ListView(padding: EdgeInsets.fromLTRB(pad, 4, pad, 40), children: [
                    _ltvCard(a, wide),
                    const SizedBox(height: 16),
                    _tiles(a, box.maxWidth - 2 * pad),
                    const SizedBox(height: 16),
                    _weekly(a),
                    const SizedBox(height: 16),
                    pair(_dollar(a), _funnel(a)),
                    const SizedBox(height: 16),
                    pair(_adSpend(a, narrow: box.maxWidth < 600), _sources(a)),
                    const SizedBox(height: 16),
                    pair(_labor(a), _overhead(a)),
                    const SizedBox(height: 16),
                    _jobsTable(a),
                    const SizedBox(height: 16),
                    _notes(a),
                  ]);
                }),
              ),
            ]),
          );
        },
      );

  // ---------- pieces

  static String _k(num cents) {
    final d = cents / 100;
    if (d.abs() >= 10000) return '\$${(d / 1000).toStringAsFixed(0)}k';
    if (d.abs() >= 1000) return '\$${(d / 1000).toStringAsFixed(1)}k';
    return '\$${d.round()}';
  }

  static String _m(int? cents) => cents == null ? '-' : money(cents);
  static String _pct(double? v, [int digits = 0]) => v == null ? '-' : '${(v * 100).toStringAsFixed(digits)}%';

  Widget _card(String title, Widget child, {String? sub, Widget? trailing}) => Container(
        padding: const EdgeInsets.all(18),
        decoration:
            BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: C.ink)),
                if (sub != null) ...[
                  const SizedBox(height: 2),
                  Text(sub, style: const TextStyle(fontSize: 12.5, color: C.muted)),
                ],
              ]),
            ),
            if (trailing != null) trailing,
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      );

  Widget _legend(List<(Color, String)> items) => Wrap(spacing: 16, runSpacing: 6, children: [
        for (final (c, t) in items)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 6),
            Text(t, style: const TextStyle(fontSize: 12.5, color: C.ink2)),
          ]),
      ]);

  Widget _empty(String s) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(s, textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
      );

  /// The headline: what a customer is worth against what one costs to get.
  Widget _ltvCard(Analytics a, bool wide) {
    final r = a.ltvToCac;
    final h = r == null ? null : ltvHealth(r);
    final (color, icon, verdict) = switch (h) {
      Health.good => (_good, Icons.check_circle_rounded, 'Healthy: each customer returns 3x or more what it cost to win them'),
      Health.fair => (_warn, Icons.error_outline_rounded, 'Thin: profitable, but under the 3:1 most businesses aim for'),
      Health.poor => (_bad, Icons.cancel_outlined, 'Losing money: customers cost more to win than they bring in'),
      null => (C.muted, Icons.info_outline_rounded, 'Needs at least one sold job and some ad spend in this period'),
    };
    final ltv = a.ltv ?? 0, cac = a.cac ?? 0;
    final top = max(1, max(ltv, cac));
    Widget bar(String label, int v, Color c) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(children: [
            SizedBox(width: 118, child: Text(label, style: const TextStyle(fontSize: 13, color: C.ink2))),
            Expanded(
              child: LayoutBuilder(
                builder: (_, b) => Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    height: 22,
                    width: max(4, b.maxWidth * v / top),
                    decoration: BoxDecoration(color: c, borderRadius: const BorderRadius.horizontal(right: Radius.circular(4))),
                  ),
                ),
              ),
            ),
            SizedBox(
                width: 96,
                child: Text(money(v), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
        );
    final left = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('LTV : CAC', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.muted, letterSpacing: 0.6)),
      const SizedBox(height: 4),
      Text(ratioLabel(r), style: const TextStyle(fontSize: 54, height: 1.05, fontWeight: FontWeight.w900, color: C.ink)),
      const SizedBox(height: 8),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 6),
        Expanded(child: Text(verdict, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
      ]),
    ]);
    final right = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      bar('Lifetime value', ltv, _cProfit),
      bar('Acquisition cost', cac, _cAds),
      const SizedBox(height: 4),
      Text(
        [
          'LTV = gross profit of an average job${a.s.referralsPerCustomer > 0 || a.s.addOnPerCustomer > 0 ? ', plus add-ons and referrals' : ''}.',
          'CAC = ad spend ${_m(a.adSpend)} ÷ ${a.won} job${a.won == 1 ? '' : 's'} won.',
          if (a.paybackShare != null)
            'The first job pays it back ${a.paybackShare! <= 1 ? 'in full' : 'only partly'}: CAC is ${_pct(a.paybackShare)} of its gross profit.',
          if (a.fullyLoadedCac != null) 'With sales commission, CAC is ${_m(a.fullyLoadedCac)}.',
        ].join(' '),
        style: const TextStyle(fontSize: 12.5, color: C.muted, height: 1.4),
      ),
    ]);
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              SizedBox(width: 340, child: left),
              const SizedBox(width: 32),
              Expanded(child: right),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [left, const SizedBox(height: 20), right]),
    );
  }

  double _tileW = 200;

  Widget _tile(String label, String value, String note, {Color? accent}) => Container(
        width: _tileW,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration:
            BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (accent != null) ...[
              Container(width: 8, height: 8, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
              const SizedBox(width: 6),
            ],
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: C.ink2))),
          ]),
          const SizedBox(height: 6),
          Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: C.ink)),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: C.muted)),
          ],
        ]),
      );

  Widget _tiles(Analytics a, double avail) {
    // Two to a row on a phone, else a fixed width that wraps.
    _tileW = avail < 600 ? (avail - 12) / 2 : 200;
    return Wrap(spacing: 12, runSpacing: 12, children: [
      _tile('Revenue sold', _m(a.revenue), '${a.won} job${a.won == 1 ? '' : 's'} approved', accent: _cRevenue),
      _tile('Gross profit', _m(a.grossProfit), '${_pct(a.grossMargin)} margin after job costs', accent: _cProfit),
      _tile('Profit after ads', _m(a.contribution), 'Gross profit less ${_m(a.adSpend)} ads'),
      if (_keeper) _tile('Net profit', _m(a.netProfit), 'Less ${_m(a.overhead)} other Books expenses'),
      _tile('Ad spend', _m(a.adSpend), 'Leads, Facebook and Google', accent: _cAds),
      _tile('Average job', _m(a.avgJob), a.avgGrossProfit == null ? '' : '${_m(a.avgGrossProfit)} gross profit each'),
      _tile('Close rate', _pct(a.closeRate), '${a.won} won of ${a.decided} decided'),
      _tile('Cost per lead', _m(a.costPerLead), '${a.newLeads} new leads, blended'),
      _tile('Cost per appointment', _m(a.costPerAppointment), '${a.appointments} qualified'),
      _tile('Price per foot', a.pricePerFt == null ? '-' : money((a.pricePerFt!).round()),
          '${NumberFormat.decimalPattern().format(a.feet.round())} ft sold'),
      _tile('Profit per foot', a.profitPerFt == null ? '-' : money(a.profitPerFt!.round()), 'Gross, before ads'),
      _tile('Revenue per labor hour', a.revenuePerLaborHour == null ? '-' : money(a.revenuePerLaborHour!.round()),
          '${a.laborHours.toStringAsFixed(0)} man-hours'),
      _tile('Collected', _m(a.collected), 'Payments recorded in the period'),
      _tile('Owed to you', _m(a.outstanding), 'Open invoice balances'),
      _tile('Pipeline, weighted', _m(a.weightedPipeline), '${_m(a.openPipeline)} open × close rate'),
    ]);
  }

  /// Revenue, gross profit and ad spend by week, side by side.
  Widget _weekly(Analytics a) {
    final weeks = a.weeks.where((w) => w.revenue != 0 || w.adSpend != 0 || w.grossProfit != 0).toList();
    final shown = weeks.length > 16 ? weeks.sublist(weeks.length - 16) : weeks;
    final top = shown.fold(0, (m, w) => max(m, max(w.revenue, max(w.adSpend, w.grossProfit))));
    final d = DateFormat('MMM d');
    return _card(
      'Revenue, profit and ad spend by week',
      shown.isEmpty
          ? _empty('Nothing sold or spent in this period yet.')
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _legend([(_cRevenue, 'Revenue sold'), (_cProfit, 'Gross profit'), (_cAds, 'Ad spend')]),
              const SizedBox(height: 14),
              SizedBox(
                height: 260,
                child: BarChart(BarChartData(
                  maxY: top * 1.15,
                  minY: min(0, shown.fold(0, (m, w) => min(m, w.grossProfit)) * 1.15),
                  barGroups: [
                    for (var i = 0; i < shown.length; i++)
                      BarChartGroupData(x: i, barsSpace: 2, barRods: [
                        _rod(shown[i].revenue, _cRevenue),
                        _rod(shown[i].grossProfit, _cProfit),
                        _rod(shown[i].adSpend, _cAds),
                      ]),
                  ],
                  gridData: FlGridData(
                      drawVerticalLine: false, getDrawingHorizontalLine: (_) => const FlLine(color: _grid, strokeWidth: 1)),
                  borderData: FlBorderData(show: false),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(),
                    rightTitles: const AxisTitles(),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 48,
                        // The top of the scale is not a round number: no label there.
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                            meta: meta,
                            child: Text(v == meta.max ? '' : _k(v), style: const TextStyle(fontSize: 11, color: C.muted))),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 26,
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(d.format(shown[v.toInt()].start), style: const TextStyle(fontSize: 11, color: C.muted)),
                        ),
                      ),
                    ),
                  ),
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) => C.ink,
                      fitInsideHorizontally: true,
                      fitInsideVertically: true,
                      getTooltipItem: (g, _, rod, i) {
                        final w = shown[g.x];
                        return BarTooltipItem(
                          'Week of ${d.format(w.start)}\n',
                          const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                          children: [
                            TextSpan(
                              text:
                                  'Revenue ${money(w.revenue)}\nGross profit ${money(w.grossProfit)}\nAd spend ${money(w.adSpend)}',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w400, fontSize: 12),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                )),
              ),
            ]),
      sub: 'Monday to Sunday. Tap a week for its numbers.',
    );
  }

  BarChartRodData _rod(int cents, Color c) => BarChartRodData(
        toY: cents.toDouble(),
        color: c,
        width: 9,
        borderRadius: cents >= 0
            ? const BorderRadius.vertical(top: Radius.circular(4))
            : const BorderRadius.vertical(bottom: Radius.circular(4)),
      );

  /// Where a dollar of sales goes: one 100% bar, then the same as a table.
  Widget _dollar(Analytics a) {
    if (a.revenue <= 0) return _card('Where each sales dollar goes', _empty('No sold jobs in this period.'));
    final parts = [
      (_cMaterials, 'Materials (track, lights, controller)', a.materials + a.misc),
      (_cLabor, 'Install labor', a.labor),
      (_cCommission, 'Sales commission', a.commission),
      (_cComp, "Workers' comp", a.workersComp),
      (_cAds, 'Advertising', a.adSpend),
      (_cProfit, 'Profit after ads', max(0, a.contribution)),
    ];
    final total = parts.fold(0, (t, p) => t + p.$3);
    return _card(
      'Where each sales dollar goes',
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 30,
            child: Row(children: [
              for (final (i, p) in parts.indexed)
                if (p.$3 > 0)
                  Expanded(
                    flex: max(1, (p.$3 * 1000 / max(1, total)).round()),
                    child: Container(
                      margin: EdgeInsets.only(right: i == parts.length - 1 ? 0 : 2),
                      color: p.$1,
                    ),
                  ),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        for (final p in parts)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: p.$1, borderRadius: BorderRadius.circular(3))),
              const SizedBox(width: 8),
              Expanded(child: Text(p.$2, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
              SizedBox(
                width: 64,
                child: Text('${(p.$3 * 100 / a.revenue).round()}¢',
                    textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              SizedBox(
                  width: 92,
                  child: Text(money(p.$3), textAlign: TextAlign.right, style: const TextStyle(color: C.muted, fontSize: 13))),
            ]),
          ),
        if (a.contribution < 0)
          Text('Ads cost more than the jobs made: a loss of ${money(-a.contribution)}.',
              style: const TextStyle(color: _bad, fontSize: 12.5)),
      ]),
      sub: 'Out of every \$1 of revenue sold, ${_m(a.revenue)} in all.',
    );
  }

  /// Leads → appointments → quotes → won.
  Widget _funnel(Analytics a) {
    final steps = [
      ('New leads', a.newLeads),
      ('Qualified appointments', a.appointments),
      ('Quotes sent', a.quotesSent),
      ('Jobs won', a.won),
    ];
    final top = max(1, steps.fold(0, (m, s) => max(m, s.$2)));
    return _card(
      'Sales funnel',
      Column(children: [
        for (final (i, s) in steps.indexed) ...[
          Row(children: [
            SizedBox(width: 160, child: Text(s.$1, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
            Expanded(
              child: LayoutBuilder(
                builder: (_, b) => Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    height: 26,
                    width: max(4, b.maxWidth * s.$2 / top),
                    decoration:
                        const BoxDecoration(color: _cRevenue, borderRadius: BorderRadius.horizontal(right: Radius.circular(4))),
                  ),
                ),
              ),
            ),
            SizedBox(
                width: 44,
                child: Text('${s.$2}', textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800))),
          ]),
          if (i < steps.length - 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(160, 3, 0, 3),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  steps[i].$2 == 0 ? '' : '${(steps[i + 1].$2 * 100 / steps[i].$2).round()}% of these reach the next step',
                  style: const TextStyle(fontSize: 11.5, color: C.muted),
                ),
              ),
            ),
        ],
      ]),
      sub: 'Each step counted by its own date in the period, so a step can be bigger than the one above it.',
    );
  }

  /// Ad spend by where it went, as a donut with the numbers beside it.
  Widget _adSpend(Analytics a, {bool narrow = false}) {
    final parts = [
      ('Lead payments (qualified)', a.conversionLab),
      ('Facebook ads', a.facebook),
      ('Google ads', a.google),
    ].where((p) => p.$2 > 0).toList();
    final total = parts.fold(0, (t, p) => t + p.$2);
    final legend = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, p) in parts.indexed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Container(
                width: 10, height: 10, decoration: BoxDecoration(color: _series[i], borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 8),
            Expanded(child: Text(p.$1, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
            Text('${money(p.$2)}  ', style: const TextStyle(fontWeight: FontWeight.w700)),
            SizedBox(
                width: 40,
                child: Text('${(p.$2 * 100 / total).round()}%',
                    textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, color: C.muted))),
          ]),
        ),
    ]);
    return _card(
      'Ad spend',
      total == 0
          ? _empty('No ad spend in this period.')
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Flex(direction: narrow ? Axis.vertical : Axis.horizontal, children: [
                SizedBox(
                  width: 150,
                  height: 150,
                  child: Stack(alignment: Alignment.center, children: [
                    PieChart(PieChartData(
                      sectionsSpace: 2,
                      centerSpaceRadius: 46,
                      startDegreeOffset: -90,
                      sections: [
                        for (final (i, p) in parts.indexed)
                          PieChartSectionData(value: p.$2.toDouble(), color: _series[i], radius: 24, showTitle: false),
                      ],
                    )),
                    Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_k(total), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      const Text('total', style: TextStyle(fontSize: 11, color: C.muted)),
                    ]),
                  ]),
                ),
                const SizedBox(width: 18, height: 14),
                if (narrow) legend else Expanded(child: legend),
              ]),
              const SizedBox(height: 10),
              Text(
                'Lead payments are the qualified-lead amounts, by the day each was marked. Facebook and Google are the daily budgets '
                'in Assumptions.${_keeper ? ' Books has ${money(a.booksAdvertising)} filed as advertising in this period, for comparing.' : ''}',
                style: const TextStyle(fontSize: 12, color: C.muted, height: 1.4),
              ),
            ]),
    );
  }

  /// Where customers came from: leads and jobs won per source.
  Widget _sources(Analytics a) {
    final rows = a.channels.values.toList()..sort((x, y) => y.leads.compareTo(x.leads));
    final top = max(1, rows.fold(0, (m, r) => max(m, r.leads)));
    return _card(
      'Lead sources',
      rows.isEmpty
          ? _empty('No new leads in this period.')
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _legend([(_cRevenue, 'Leads'), (_cProfit, 'Won')]),
              const SizedBox(height: 12),
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    SizedBox(
                        width: 96, child: Text(sourceLabel(r.channel), style: const TextStyle(fontSize: 13.5, color: C.ink2))),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (_, b) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Container(
                            height: 12,
                            width: max(3, b.maxWidth * r.leads / top),
                            decoration: const BoxDecoration(
                                color: _cRevenue, borderRadius: BorderRadius.horizontal(right: Radius.circular(4))),
                          ),
                          const SizedBox(height: 2),
                          Container(
                            height: 12,
                            width: max(3, b.maxWidth * r.won / top),
                            decoration: const BoxDecoration(
                                color: _cProfit, borderRadius: BorderRadius.horizontal(right: Radius.circular(4))),
                          ),
                        ]),
                      ),
                    ),
                    SizedBox(
                      width: 130,
                      child: Text('${r.leads} · ${r.won} won · ${_pct(r.closeRate)}',
                          textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                ),
            ]),
      sub: 'Leads created in the period, and how many of them bought.',
    );
  }

  Widget _row(String a, String b, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(
              child: Text(a,
                  style: TextStyle(
                      fontSize: 13.5, color: bold ? C.ink : C.ink2, fontWeight: bold ? FontWeight.w700 : FontWeight.w400))),
          Text(b, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
        ]),
      );

  Widget _labor(Analytics a) {
    final est = a.jobs.where((j) => j.laborEstimated).length;
    return _card(
      'Labor and materials',
      Column(children: [
        _row('Man-hours on sold jobs', a.laborHours.toStringAsFixed(1)),
        _row(
            'Hours per 100 ft',
            a.actualHrsPer100Ft == null
                ? '${a.s.hrsPer100Ft} (assumed)'
                : '${a.actualHrsPer100Ft!.toStringAsFixed(1)} (clocked)'),
        _row('Labor cost', _m(a.labor)),
        _row('Labor share of revenue', a.revenue == 0 ? '-' : _pct(a.labor / a.revenue)),
        const Divider(color: C.line),
        _row('Materials, modeled', _m(a.materials + a.misc)),
        _row('Materials share of revenue', a.revenue == 0 ? '-' : _pct((a.materials + a.misc) / a.revenue)),
        if (_keeper) _row('Materials bought (Books)', _m(a.booksMaterials)),
        if (est > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '$est of ${a.jobs.length} jobs have no clocked hours yet, so their labor is estimated from the hours per 100 ft.',
              style: const TextStyle(fontSize: 12, color: C.muted),
            ),
          ),
      ]),
      sub: 'Labor from the time clock (jobs clocked into); materials from feet sold × Assumptions.',
    );
  }

  Widget _overhead(Analytics a) {
    if (!_keeper) return _card('Other expenses', _empty('Only people who keep the Books see these.'));
    final rows = a.overheadByCategory.entries.toList()..sort((x, y) => y.value.compareTo(x.value));
    final top = max(1, rows.fold(0, (m, e) => max(m, e.value)));
    return _card(
      'Other expenses (Books)',
      rows.isEmpty
          ? _empty('No other expenses filed in this period.')
          : Column(children: [
              for (final e in rows.take(10))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    SizedBox(
                        width: 150,
                        child:
                            Text(e.key, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (_, b) => Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            height: 14,
                            width: max(3, b.maxWidth * e.value / top),
                            decoration: const BoxDecoration(
                                color: _cComp, borderRadius: BorderRadius.horizontal(right: Radius.circular(4))),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                        width: 84,
                        child: Text(money(e.value),
                            textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700))),
                  ]),
                ),
              const Divider(color: C.line),
              _row('Total', money(a.overhead), bold: true),
            ]),
      sub: 'Overhead, not counting materials, ads and wages (those are above).',
    );
  }

  Widget _jobsTable(Analytics a) {
    final list = [...a.jobs]..sort((x, y) => y.soldAt.compareTo(x.soldAt));
    const head = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: C.ink2);
    final d = DateFormat('MMM d');
    Widget cell(String s, {double w = 90, bool bold = false, Color? color}) => SizedBox(
          width: w,
          child: Text(s,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w700 : FontWeight.w400, color: color ?? C.ink)),
        );
    return _card(
      'Job profitability',
      list.isEmpty
          ? _empty('No sold jobs in this period.')
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const SizedBox(width: 56, child: Text('Sold', style: head)),
                  const SizedBox(width: 190, child: Text('Customer', style: head)),
                  for (final h in ['Feet', 'Price', 'Materials', 'Labor', 'Commission', 'Gross profit', 'Margin'])
                    SizedBox(width: h == 'Gross profit' ? 100 : 90, child: Text(h, textAlign: TextAlign.right, style: head)),
                ]),
                const Divider(color: C.line),
                for (final j in list)
                  InkWell(
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: j.customerId))),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(children: [
                        SizedBox(
                            width: 56, child: Text(d.format(j.soldAt), style: const TextStyle(fontSize: 13, color: C.muted))),
                        SizedBox(
                            width: 190,
                            child: Text(j.name.isEmpty ? 'Customer' : j.name,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
                        cell(j.feet == 0 ? '-' : j.feet.round().toString()),
                        cell(money(j.revenue)),
                        cell(money(j.materials + j.misc)),
                        cell('${money(j.labor)}${j.laborEstimated ? '*' : ''}'),
                        cell(money(j.commission)),
                        cell(money(j.grossProfit), w: 100, bold: true, color: j.grossProfit < 0 ? _bad : null),
                        cell(_pct(j.margin), color: j.margin < 0.3 ? _bad : null),
                      ]),
                    ),
                  ),
                const Divider(color: C.line),
                Row(children: [
                  const SizedBox(width: 246, child: Text('Total', style: TextStyle(fontWeight: FontWeight.w800))),
                  cell(a.feet.round().toString(), bold: true),
                  cell(money(a.revenue), bold: true),
                  cell(money(a.materials + a.misc), bold: true),
                  cell(money(a.labor), bold: true),
                  cell(money(a.commission), bold: true),
                  cell(money(a.grossProfit), w: 100, bold: true),
                  cell(_pct(a.grossMargin), bold: true),
                ]),
              ]),
            ),
      sub: "Gross profit = price less materials, labor, commission and workers' comp. * labor estimated (no clocked hours). "
          'Margins under 30% in red.',
    );
  }

  Widget _notes(Analytics a) => Text(
        'How these are worked out: revenue is approved quotes by the day they were approved; job costs use the Assumptions '
        '(track ${money((a.s.trackPerFt * 100).round())}/ft, lights ${money((a.s.lightsPerFt * 100).round())}/ft, '
        'controller ${money((a.s.controllerCost * 100).round())}, commission ${a.s.commissionPct.toStringAsFixed(0)}%, '
        "workers' comp ${money((a.s.workersCompPerJob * 100).round())}/job, labor ${money((a.s.laborRate * 100).round())}/h). "
        'LTV is gross-profit lifetime value; a 3:1 LTV:CAC is the common rule of thumb for healthy unit economics. '
        'Tap Assumptions to correct any of them.',
        style: const TextStyle(fontSize: 12, color: C.muted, height: 1.5),
      );

  // ---------- assumptions

  Future<void> _editAssumptions() async {
    final s = settings.copy();
    final ctl = {for (final e in s.numbers.entries) e.key: TextEditingController(text: _trim(e.value))};
    const groups = [
      (
        'Materials',
        [
          ('trackPerFt', 'Track, per ft', '\$'),
          ('lightsPerFt', 'Lights, per ft', '\$'),
          ('controllerCost', 'Controller, each', '\$'),
          ('miscPerJob', 'Misc. materials, per job', '\$')
        ]
      ),
      (
        'Labor and job costs',
        [
          ('laborRate', 'Labor, per man-hour', '\$'),
          ('hrsPer100Ft', 'Man-hours per 100 ft (until clocked)', ''),
          ('commissionPct', 'Sales commission', '%'),
          ('workersCompPerJob', "Workers' comp, per job", '\$')
        ]
      ),
      ('Ad budgets', [('facebookPerDay', 'Facebook, per day', '\$'), ('googlePerDay', 'Google, per day', '\$')]),
      (
        'Lifetime value',
        [
          ('addOnPerCustomer', 'Add-on revenue per customer, later', '\$'),
          ('referralsPerCustomer', 'Referred customers per customer', ''),
          ('warrantyPerCustomer', 'Warranty service per customer', '\$')
        ]
      ),
    ];
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          Widget date(String key, String label) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(label, style: const TextStyle(color: C.ink2)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  OutlinedButton(
                    onPressed: () async {
                      final d = await showDatePicker(
                          context: ctx,
                          initialDate: s.dates[key] ?? DateTime.now(),
                          firstDate: DateTime(2024),
                          lastDate: DateTime.now().add(const Duration(days: 365)));
                      if (d != null) set(() => s.setDate(key, d));
                    },
                    child: Text(s.dates[key] == null ? 'Not set' : DateFormat('MMM d, y').format(s.dates[key]!)),
                  ),
                  if (s.dates[key] != null)
                    IconButton(
                        tooltip: 'Clear',
                        onPressed: () => set(() => s.setDate(key, null)),
                        icon: const Icon(Icons.close_rounded, size: 18)),
                ]),
              );
          return AlertDialog(
            title: const Text('Assumptions'),
            scrollable: true,
            content: SizedBox(
              width: 440,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('Numbers Porchlight cannot know yet. Defaults are from the season spreadsheet.',
                    style: TextStyle(fontSize: 12.5, color: C.muted)),
                for (final (title, fields) in groups) ...[
                  const SizedBox(height: 16),
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
                  for (final (k, label, unit) in fields)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: TextField(
                        controller: ctl[k],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: label,
                          isDense: true,
                          prefixText: unit == '\$' ? '\$ ' : null,
                          suffixText: unit == '%' ? '%' : null,
                        ),
                      ),
                    ),
                  if (title == 'Ad budgets') ...[
                    date('facebookStart', 'Facebook started'),
                    date('facebookEnd', 'Facebook stopped'),
                    date('googleStart', 'Google started'),
                    date('googleEnd', 'Google stopped'),
                  ],
                ],
              ]),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  final d = AnSettings.defaults();
                  set(() {
                    d.numbers.forEach((k, v) => ctl[k]!.text = _trim(v));
                    d.dates.forEach(s.setDate);
                  });
                },
                child: const Text('Reset to defaults'),
              ),
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
            ],
          );
        },
      ),
    );
    if (saved == true) {
      for (final e in ctl.entries) {
        final v = double.tryParse(e.value.text.replaceAll(RegExp(r'[^0-9.]'), ''));
        if (v != null && v >= 0) s.setNumber(e.key, v);
      }
      await _saveSettings(s);
    }
    for (final c in ctl.values) {
      c.dispose();
    }
  }

  static String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
}
