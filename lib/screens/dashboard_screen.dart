import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth.dart';
import '../crm/call_outcome.dart' show dismissFollowUp;
import '../crm/crm.dart';
import '../crm/csv_io.dart';
import '../crm/customer.dart';
import '../crm/customer_screen.dart';
import '../crm/desk.dart';
import '../crm/invoice.dart';
import '../crm/invoice_screen.dart';
import '../crm/jobs.dart';
import '../crm/quote.dart';
import '../crm/quote_screen.dart';
import '../crm/reports_screen.dart';
import '../crm/sales.dart';
import '../crm/sales_lists.dart' show pickCustomer;
import '../models.dart';
import '../schedule.dart';
import '../store.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'dash_insights.dart';
import 'dash_widgets.dart';
import 'up_next.dart';

/// The web app's welcome page: tiles the user picks, orders and sizes
/// (Customize). The phone app keeps the door-knocking Home.

/// Every tile there is. [pricing] tiles are hidden from people who do not see
/// prices (setters).
enum DashTile {
  quickActions('Quick actions', Icons.bolt_rounded),
  cash('Cash on hand', Icons.account_balance_outlined, pricing: true),
  tasks('Tasks: installs and inventory', Icons.checklist_rounded),
  customerMap('Customer map', Icons.map_outlined),
  ytdSales('YTD sales', Icons.bar_chart_rounded, pricing: true),
  closeRatio('Close ratio', Icons.percent_rounded, pricing: true),
  avgTicket('Average ticket', Icons.confirmation_number_outlined, pricing: true),
  outstanding('Outstanding invoices', Icons.receipt_long_outlined, pricing: true),
  salesByService('Sales by service (this year)', Icons.donut_large_rounded, pricing: true),
  leadsBySource('Leads by source (last 30 days)', Icons.pie_chart_outline_rounded),
  leadHub('Lead hub', Icons.hub_outlined, pricing: true),
  followUps('Follow-ups due', Icons.alarm_rounded),
  waitingQuotes('Quotes waiting on customers', Icons.hourglass_top_rounded, pricing: true),
  recentlyOpened('Recently opened', Icons.visibility_outlined, pricing: true),
  installs('Upcoming installs', Icons.construction_outlined),
  appointments('Upcoming appointments', Icons.calendar_month_outlined),
  money('Money', Icons.payments_outlined, pricing: true),
  salesMonth('Sales this month', Icons.trending_up_rounded, pricing: true),
  pipeline('Pipeline', Icons.view_kanban_outlined),
  newCustomers('New customers', Icons.person_add_alt_rounded),
  leaderboard('Leaderboard this month', Icons.emoji_events_outlined, pricing: true),
  doorStats('Door knocking', Icons.location_on_outlined);

  final String title;
  final IconData icon;
  final bool pricing; // shows prices: hidden from setters
  const DashTile(this.title, this.icon, {this.pricing = false});

  static DashTile? parse(String s) => DashTile.values.where((t) => t.name == s).firstOrNull;
}

/// One placed tile: which, and whether it spans two columns.
class DashItem {
  final DashTile tile;
  final bool wide;
  const DashItem(this.tile, {this.wide = false});
  Map<String, dynamic> toJson() => {'t': tile.name, 'w': wide};
}

/// The saved layout. Pure, so it can be tested.
class DashLayout {
  static List<DashItem> defaults({required bool seesMoney}) => seesMoney
      ? const [
          DashItem(DashTile.quickActions, wide: true),
          DashItem(DashTile.cash),
          DashItem(DashTile.tasks),
          DashItem(DashTile.followUps),
          DashItem(DashTile.customerMap, wide: true),
          DashItem(DashTile.leadHub),
          DashItem(DashTile.ytdSales, wide: true),
          DashItem(DashTile.closeRatio),
          DashItem(DashTile.avgTicket),
          DashItem(DashTile.outstanding),
          DashItem(DashTile.waitingQuotes),
          DashItem(DashTile.salesByService, wide: true),
          DashItem(DashTile.leadsBySource),
          DashItem(DashTile.installs),
          DashItem(DashTile.recentlyOpened),
          DashItem(DashTile.pipeline),
        ]
      : const [
          DashItem(DashTile.quickActions, wide: true),
          DashItem(DashTile.followUps),
          DashItem(DashTile.customerMap, wide: true),
          DashItem(DashTile.appointments),
          DashItem(DashTile.doorStats),
          DashItem(DashTile.newCustomers),
        ];

  static String encode(List<DashItem> items) => jsonEncode([for (final i in items) i.toJson()]);

  /// Unknown or repeated tiles are dropped; bad JSON gives null (use defaults).
  static List<DashItem>? decode(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      final seen = <DashTile>{};
      return [
        for (final j in (jsonDecode(s) as List).whereType<Map>())
          if (DashTile.parse('${j['t']}') case final t? when seen.add(t)) DashItem(t, wide: j['w'] == true),
      ];
    } catch (_) {
      return null;
    }
  }

  static String key(String uid) => 'porchlight.dash.v1.$uid';

  /// Tiles added after people saved a layout: put in once, right after
  /// Quick actions, so they show up without Customize. Pure, for tests.
  static const added = [DashTile.cash, DashTile.tasks];
  static List<DashItem> withAdded(List<DashItem> items) {
    final missing = [for (final t in added) if (!items.any((i) => i.tile == t)) DashItem(t)];
    if (missing.isEmpty) return items;
    final at = items.indexWhere((i) => i.tile == DashTile.quickActions) + 1;
    return [...items.sublist(0, at), ...missing, ...items.sublist(at)];
  }

  static String addedKey(String uid) => 'porchlight.dash.added.v2.$uid';
}

class DashboardScreen extends StatefulWidget {
  final ValueChanged<int> onGo; // switch the shell to a tab
  final void Function(House) onOpenHouse;
  const DashboardScreen({super.key, required this.onGo, required this.onOpenHouse});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  List<DashItem>? saved;

  // Tab indexes in main.dart (Tabs).
  static const _tMap = 1, _tCalendar = 2, _tCustomers = 3, _tQuotes = 5, _tInvoices = 6, _tPipeline = 8, _tReports = 9, _tInstalls = 10;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Layouts are saved per person on this device (browser storage on the web).
  static String _uid() {
    try {
      return Auth.instance.user?.uid ?? '';
    } catch (_) {
      return ''; // no Firebase (tests)
    }
  }

  Future<void> _load() async {
    final uid = _uid();
    try {
      final p = await SharedPreferences.getInstance();
      var s = DashLayout.decode(p.getString(DashLayout.key(uid)));
      // Once per person: new tiles join a layout saved before they existed
      // (removing them afterwards with Customize sticks).
      if (s != null && p.getBool(DashLayout.addedKey(uid)) != true) {
        s = DashLayout.withAdded(s);
        await p.setString(DashLayout.key(uid), DashLayout.encode(s));
      }
      await p.setBool(DashLayout.addedKey(uid), true);
      if (mounted) setState(() => saved = s);
    } catch (_) {}
  }

  Future<void> _save(List<DashItem>? items) async {
    setState(() => saved = items);
    final uid = _uid();
    try {
      final p = await SharedPreferences.getInstance();
      if (items == null) {
        await p.remove(DashLayout.key(uid));
      } else {
        await p.setString(DashLayout.key(uid), DashLayout.encode(items));
      }
    } catch (_) {}
  }

  List<DashItem> get _items {
    final money = sales.allowed;
    return [
      for (final i in saved ?? DashLayout.defaults(seesMoney: money))
        if ((money || !i.tile.pricing) && (i.tile != DashTile.cash || team.keepsBooks)) i,
    ];
  }

  void _push(Widget w) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([crm, sales, jobs, schedule, store, team]),
        builder: (context, _) {
          final items = _items;
          final hour = DateTime.now().hour;
          final first = (team.me?.name ?? '').split(' ').first;
          return Material(
            color: deskBg,
            child: Column(children: [
              DashHero(
                greeting: '${hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening'}'
                    '${first.isEmpty ? '' : ', $first'}',
                night: hour < 6 || hour >= 19,
                onCustomize: _customize,
              ),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  final w = box.maxWidth - 56;
                  final cols = w >= 1250 ? 3 : (w >= 760 ? 2 : 1);
                  const gap = 16.0;
                  final colW = (w - gap * (cols - 1)) / cols;
                  return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
                    // Everyone's clock, first thing (same clock as Start Door Knocking).
                    // Next / last event and what is due, with its buttons. Every role.
                    UpNextCard(onOpenHouse: widget.onOpenHouse),
                    if (items.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 60),
                        child: Center(child: Text('No tiles. Click Customize to add some.', style: TextStyle(color: C.ink2))),
                      ),
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: _masonry(items, cols, colW, gap)),
                  ]);
                }),
              ),
            ]),
          );
        },
      );

  // ---------------------------------------------------------------- layout

  /// Rough rendered height of each tile, for packing columns. Only has to be
  /// close: it decides which column a tile goes in, not its size.
  static double _est(DashTile t) => switch (t) {
        DashTile.quickActions => 110,
        DashTile.customerMap => 400,
        DashTile.cash => 420,
        DashTile.tasks => 360,
        DashTile.followUps || DashTile.closeRatio || DashTile.avgTicket || DashTile.salesMonth => 170,
        DashTile.ytdSales || DashTile.salesByService || DashTile.leadsBySource => 320,
        _ => 260,
      };

  /// Lays tiles out without the holes a plain grid leaves when a short tile
  /// sits next to a tall one. A wide tile takes two columns and the short
  /// tiles after it stack in the column beside it; the rest fill whichever
  /// column is shortest, in order.
  List<Widget> _masonry(List<DashItem> items, int cols, double colW, double gap) {
    var n = 0;
    Widget tile(DashItem i, double w) => Padding(
          padding: EdgeInsets.only(bottom: gap),
          child: SizedBox(
            width: w,
            // Tiles rise and fade in, one after another.
            child: Entrance(key: ValueKey(i.tile), delay: ++n, child: _Card(tile: i.tile, child: _body(i.tile))),
          ),
        );
    if (cols == 1) return [for (final i in items) tile(i, colW)];

    Widget columns(List<DashItem> run) {
      final lanes = List.generate(cols, (_) => <DashItem>[]);
      final h = List.filled(cols, 0.0);
      for (final i in run) {
        var k = 0;
        for (var c = 1; c < cols; c++) {
          if (h[c] < h[k]) k = c;
        }
        lanes[k].add(i);
        h[k] += _est(i.tile) + gap;
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (var c = 0; c < cols; c++) ...[
          if (c > 0) SizedBox(width: gap),
          SizedBox(width: colW, child: Column(children: [for (final i in lanes[c]) tile(i, colW)])),
        ],
      ]);
    }

    if (cols >= 3) return [_lanes(items, tile, colW, gap)];

    // Two columns: wide tiles take a full row, short ones pack below.
    final out = <Widget>[];
    var k = 0;
    while (k < items.length) {
      final i = items[k];
      var j = k + 1;
      while (j < items.length && !items[j].wide) {
        j++;
      }
      final run = items.sublist(i.wide ? k + 1 : k, j);
      if (i.wide) out.add(tile(i, colW * 2 + gap));
      if (run.isNotEmpty) out.add(columns(run));
      k = j;
    }
    return out;
  }

  /// Three columns as two independent lanes: a main lane two columns wide
  /// (wide tiles, and short tiles in pairs) and a side lane one column wide.
  /// Each short tile goes to whichever lane is shorter, so neither lane
  /// waits on the other and no holes open up.
  Widget _lanes(List<DashItem> items, Widget Function(DashItem, double) tile, double colW, double gap) {
    final main = <Widget>[], side = <Widget>[];
    var mainH = 0.0, sideH = 0.0;
    DashItem? half; // a short tile waiting for a partner in the main lane

    void pair(DashItem a, DashItem? b) {
      main.add(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        tile(a, colW),
        SizedBox(width: gap),
        if (b != null) tile(b, colW) else SizedBox(width: colW),
      ]));
      mainH += (b == null ? _est(a.tile) : (_est(a.tile) > _est(b.tile) ? _est(a.tile) : _est(b.tile))) + gap;
    }

    for (final i in items) {
      if (i.wide) {
        // A short tile left waiting would leave half a row empty: give it to the side.
        if (half != null) {
          side.add(tile(half, colW));
          sideH += _est(half.tile) + gap;
          half = null;
        }
        main.add(tile(i, colW * 2 + gap));
        mainH += _est(i.tile) + gap;
      } else if (half != null) {
        pair(half, i);
        half = null;
      } else if (sideH <= mainH) {
        side.add(tile(i, colW));
        sideH += _est(i.tile) + gap;
      } else {
        half = i;
      }
    }
    if (half != null) {
      if (sideH <= mainH) {
        side.add(tile(half, colW));
      } else {
        pair(half, null);
      }
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: colW * 2 + gap, child: Column(children: main)),
      SizedBox(width: gap),
      SizedBox(width: colW, child: Column(children: side)),
    ]);
  }

  // ---------------------------------------------------------------- tiles

  Widget _body(DashTile t) => switch (t) {
        DashTile.quickActions => _quick(),
        DashTile.cash => const SizedBox.shrink(),
        DashTile.tasks => const SizedBox.shrink(),
        DashTile.followUps => _followUps(),
        DashTile.waitingQuotes => _waiting(),
        DashTile.recentlyOpened => _opened(),
        DashTile.installs => _installs(),
        DashTile.appointments => _appts(),
        DashTile.money => _money(),
        DashTile.salesMonth => _salesMonth(),
        DashTile.pipeline => _pipeline(),
        DashTile.newCustomers => _newCustomers(),
        DashTile.leaderboard => _leaders(),
        DashTile.doorStats => _doors(),
        DashTile.customerMap =>
          CustomerMap(onOpen: (c) => _push(CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse))),
        DashTile.ytdSales => _ytd(),
        DashTile.closeRatio => _closeRatio(),
        DashTile.avgTicket => _avgTicket(),
        DashTile.outstanding => OutstandingList(invoices: _ins.unpaid, onOpen: (i) => _push(InvoiceScreen(id: i.id))),
        DashTile.salesByService => _salesByService(),
        DashTile.leadsBySource => _leadsBySource(),
        DashTile.leadHub => _leadHub(),
      };

  Insights get _ins => Insights(
        now: DateTime.now(),
        quotes: sales.quotes.values.toList(),
        invoices: sales.invoices.values.toList(),
        customers: crm.customers.values.toList(),
      );

  Widget _ytd() {
    final x = _ins;
    final byMonth = x.salesByMonth();
    final ytd = byMonth.fold(0, (s, v) => s + v);
    final lastYear = x.quotes
        .where((q) =>
            q.status == QuoteStatus.approved && q.chosenOption != null && q.approvedAt?.year == x.now.year - 1)
        .fold(0, (s, q) => s + q.total(q.chosenOption!));
    return InkWell(
      onTap: () => widget.onGo(_tReports),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        BigStat(money(ytd), 'Approved quotes this year (YTD)',
            sub: lastYear == 0
                ? 'No sales last year to compare'
                : '${((ytd - lastYear) * 100 / lastYear).round()}% vs all of last year'),
        const SizedBox(height: 14),
        MonthBars(cents: byMonth, currentMonth: x.now.month),
      ]),
    );
  }

  Widget _closeRatio() {
    final x = _ins;
    String pct(double? r) => r == null ? '-' : '${(r * 100).toStringAsFixed(r == 1 || r == 0 ? 0 : 1)}%';
    return BigStat(pct(x.closeRatio(x.yearStart)), 'YTD close ratio',
        sub: 'This month: ${pct(x.closeRatio(x.monthStart))}');
  }

  Widget _avgTicket() {
    final x = _ins;
    final y = x.avgTicket(x.yearStart), m = x.avgTicket(x.monthStart);
    return BigStat(y == null ? '-' : money(y), 'YTD average ticket', sub: 'This month: ${m == null ? '-' : money(m)}');
  }

  Widget _salesByService() {
    final x = _ins;
    final parts = slices(x.salesByService(x.yearStart));
    if (parts.isEmpty) return const Text('No approved quotes this year yet.', style: TextStyle(color: C.muted));
    final st = x.salesStatus(x.yearStart);
    final status = [
      ('Paid', st.paid, const Color(0xFF1BAF7A)),
      ('Serviced, not paid', st.servicedOwed, const Color(0xFFEDA100)),
      ('Not paid, not installed yet', st.notServiced, const Color(0xFF2A78D6)),
    ].where((p) => p.$2 > 0).toList();
    Widget titled(String t, Widget w, String foot) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.ink2)),
          const SizedBox(height: 8),
          w,
          const SizedBox(height: 6),
          Text(foot, style: const TextStyle(fontSize: 12, color: C.muted)),
        ]);
    final a = titled('By service', Donut(parts: parts, fmt: money), 'Line items before tax and discounts.');
    final b = titled('Paid / serviced / not paid', Donut(parts: status, fmt: money),
        'Approved quote totals; payments from their invoices.');
    return LayoutBuilder(
      builder: (_, c) => c.maxWidth < 760
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [a, const SizedBox(height: 20), b])
          : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: a),
              const SizedBox(width: 28),
              Expanded(child: b),
            ]),
    );
  }

  Widget _leadsBySource() {
    final x = _ins;
    final parts = slices(x.leadsBySource(x.last30));
    if (parts.isEmpty) return const Text('No new customers in the last 30 days.', style: TextStyle(color: C.muted));
    return Donut(parts: parts, fmt: (n) => '$n', centerLabel: 'Leads');
  }

  Widget _leadHub() {
    final x = _ins;
    Widget row(String a, String b, int n, VoidCallback onTap) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  Text(b, style: const TextStyle(fontSize: 12.5, color: C.ink2)),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(8)),
                child: Text('$n', style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        );
    return Column(children: [
      row('Open', 'Quotes waiting on customers', x.openEstimates, () => widget.onGo(_tQuotes)),
      const Divider(height: 1, color: C.line),
      row('Accepted', 'Approved in the last 30 days', x.acceptedSince(x.last30), () => widget.onGo(_tQuotes)),
      const Divider(height: 1, color: C.line),
      row('Unpaid', 'Invoices with a balance', x.unpaid.length, () => widget.onGo(_tInvoices)),
    ]);
  }

  Widget _quick() => Wrap(spacing: 10, runSpacing: 10, children: [
        DeskButton('New customer', Icons.person_add_alt_rounded, primary: true, onPressed: () async {
          final c = await Navigator.of(context).push(MaterialPageRoute<Customer>(
            builder: (_) => CustomerEditScreen(customer: Customer(id: '', source: 'other')),
          ));
          if (c != null && mounted) _push(CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse));
        }),
        if (sales.allowed)
          DeskButton('New quote', Icons.request_quote_outlined, onPressed: () async {
            final c = await pickCustomer(context);
            if (c == null || !mounted) return;
            final q = await Navigator.of(context).push(MaterialPageRoute<Quote>(
              builder: (_) => QuoteEditScreen(quote: QuoteEditScreen.blank(c)),
            ));
            if (q != null && mounted) _push(QuoteScreen(id: q.id));
          }),
        DeskButton('Import customers', Icons.upload_file_rounded, onPressed: () async {
          final m = ScaffoldMessenger.of(context);
          try {
            final r = await importCustomers();
            if (r != null) snack(m, 'Imported ${r.$1}${r.$2 > 0 ? ', skipped ${r.$2} already here' : ''}.');
          } catch (_) {
            snack(m, 'Could not read that file. Save it as CSV and try again.');
          }
        }),
        DeskButton('Pipeline', Icons.view_kanban_outlined, onPressed: () => widget.onGo(_tPipeline)),
        DeskButton('Calendar', Icons.calendar_month_outlined, onPressed: () => widget.onGo(_tCalendar)),
        DeskButton('Map', Icons.location_on_outlined, onPressed: () => widget.onGo(_tMap)),
      ]);

  Widget _followUps() {
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day + 1);
    final due = crm.all.where((c) => c.followUpAt != null && c.followUpAt!.isBefore(end)).toList()
      ..sort((a, b) => a.followUpAt!.compareTo(b.followUpAt!));
    return _list(
      empty: 'Nothing due today.',
      rows: [
        for (final c in due)
          _Row(
            title: c.name,
            sub: c.nextStep.isEmpty ? 'Follow up' : c.nextStep,
            trail: c.followUpAt!.isBefore(now) && c.followUpAt!.day != now.day ? 'Overdue' : fmtTime(c.followUpAt!),
            trailColor: c.followUpAt!.isBefore(now) ? C.red : C.ink2,
            onTap: () => _push(CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse)),
            onDismiss: () => dismissFollowUp(context, c),
          ),
      ],
      more: () => widget.onGo(_tPipeline),
    );
  }

  Widget _waiting() {
    final qs = sales.quotes.values.where((q) => q.status == QuoteStatus.sent).toList()
      ..sort((a, b) => (a.sentAt ?? a.createdAt).compareTo(b.sentAt ?? b.createdAt));
    return _list(
      empty: 'No quotes waiting.',
      rows: [
        for (final q in qs)
          _Row(
            title: q.customerName,
            sub: '${q.number} · sent ${q.sentAt == null ? '-' : DateFormat('MMM d').format(q.sentAt!)}'
                '${q.viewedAt == null ? ' · not opened' : ' · opened ${q.views}x'}',
            trail: q.rangeLabel,
            onTap: () => _push(QuoteScreen(id: q.id)),
          ),
      ],
      more: () => widget.onGo(_tQuotes),
    );
  }

  Widget _opened() {
    final since = DateTime.now().subtract(const Duration(days: 7));
    final rows = <(DateTime, _Row)>[
      for (final q in sales.quotes.values)
        if (q.viewedAt != null && q.viewedAt!.isAfter(since))
          (q.viewedAt!, _Row(title: q.customerName, sub: 'Quote ${q.number} · ${q.views}x', trail: _ago(q.viewedAt!),
              onTap: () => _push(QuoteScreen(id: q.id)))),
      for (final i in sales.invoices.values)
        if (i.viewedAt != null && i.viewedAt!.isAfter(since))
          (i.viewedAt!, _Row(title: i.customerName, sub: 'Invoice ${i.number} · ${i.views}x', trail: _ago(i.viewedAt!),
              onTap: () => _push(InvoiceScreen(id: i.id)))),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return _list(empty: 'No quotes or invoices opened this week.', rows: [for (final r in rows) r.$2]);
  }

  Widget _installs() {
    final today = DateTime.now().copyWith(hour: 0, minute: 0);
    final js = jobs.sorted.where((j) => j.status == JobStatus.scheduled && j.startAt.isAfter(today)).toList();
    return _list(
      empty: 'No installs scheduled.',
      rows: [
        for (final j in js)
          _Row(
            title: j.customerName,
            sub: [if (j.crewNames.isNotEmpty) j.crewNames.join(', '), if (j.address.isNotEmpty) j.address].join(' · '),
            trail: DateFormat('EEE MMM d, h:mm a').format(j.startAt),
            onTap: () => widget.onGo(_tInstalls),
          ),
      ],
      more: () => widget.onGo(_tInstalls),
    );
  }

  Widget _appts() {
    final now = DateTime.now();
    final list = schedule.appts.values
        .where((a) => a.status == ApptStatus.booked && a.endAt.isAfter(now))
        .toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    return _list(
      empty: 'No upcoming appointments.',
      rows: [
        for (final a in list)
          _Row(
            title: a.details.customer.isEmpty ? 'Appointment' : a.details.customer,
            sub: [a.details.address, if (a.closerName.isNotEmpty) 'with ${a.closerName}'].where((e) => e.isNotEmpty).join(' · '),
            trail: DateFormat('EEE h:mm a').format(a.startAt),
            onTap: () => widget.onGo(_tCalendar),
          ),
      ],
      more: () => widget.onGo(_tCalendar),
    );
  }

  Widget _money() {
    final owed = sales.invoices.values.where((i) => i.status == InvoiceStatus.sent);
    final late = owed.where(sales.isOverdue);
    final month = DateTime(DateTime.now().year, DateTime.now().month);
    final collected = sales.invoices.values.expand((i) => i.payments).where((p) => !p.at.isBefore(month)).fold(0, (s, p) => s + p.amount);
    return InkWell(
      onTap: () => widget.onGo(_tInvoices),
      child: Row(children: [
        _stat('Outstanding', money(owed.fold(0, (s, i) => s + i.balance))),
        _stat('Overdue', money(late.fold(0, (s, i) => s + i.balance)), color: late.isEmpty ? C.ink : C.red),
        _stat('Collected this month', money(collected), color: const Color(0xFF0A7C66)),
      ]),
    );
  }

  Report _monthReport() => Report.build(
        from: DateTime(DateTime.now().year, DateTime.now().month),
        customers: crm.customers.values,
        quotes: sales.quotes.values,
        invoices: sales.invoices.values,
      );

  Widget _salesMonth() {
    final r = _monthReport();
    return InkWell(
      onTap: () => widget.onGo(_tReports),
      child: Row(children: [
        _stat('Sold', money(r.soldValue)),
        _stat('Jobs', '${r.sold}'),
        _stat('Close rate', r.closeRate == null ? '-' : '${r.closeRate}%'),
      ]),
    );
  }

  Widget _leaders() {
    final r = _monthReport();
    return _list(
      empty: 'No sales yet this month.',
      rows: [
        for (var i = 0; i < r.reps.length; i++)
          _Row(
            title: '${i + 1}. ${r.reps[i].name}',
            sub: '${r.reps[i].won} won · ${r.reps[i].leads} customers',
            trail: money(r.reps[i].wonValue),
            onTap: () => widget.onGo(_tReports),
          ),
      ],
    );
  }

  Widget _pipeline() {
    final all = crm.all;
    return InkWell(
      onTap: () => widget.onGo(_tPipeline),
      child: Column(children: [
        for (final s in Stage.values.where((s) => s != Stage.lost))
          Builder(builder: (context) {
            final n = all.where((c) => c.stage == s).length;
            final top = all.isEmpty ? 1 : Stage.values.map((x) => all.where((c) => c.stage == x).length).reduce((a, b) => a > b ? a : b);
            return Tooltip(
              message: '${s.label}: $n',
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(children: [
                  SizedBox(width: 96, child: Text(s.label, style: const TextStyle(fontSize: 13.5))),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (_, b) => Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          height: 10,
                          width: n == 0 ? 0 : (b.maxWidth * n / (top == 0 ? 1 : top)).clamp(4, b.maxWidth),
                          decoration: BoxDecoration(
                            color: s.color,
                            borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                      width: 36,
                      child: Text('$n', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5, color: C.ink2))),
                ]),
              ),
            );
          }),
      ]),
    );
  }

  Widget _newCustomers() {
    final list = crm.customers.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return _list(
      empty: 'No customers yet.',
      rows: [
        for (final c in list)
          _Row(
            title: c.name,
            sub: [c.stage.label, if (c.city.isNotEmpty) c.city].join(' · '),
            trail: DateFormat('MMM d').format(c.createdAt),
            onTap: () => _push(CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse)),
          ),
      ],
      more: () => widget.onGo(_tCustomers),
    );
  }

  Widget _doors() {
    final now = DateTime.now();
    final today = store.stats(DateTime(now.year, now.month, now.day));
    final week = store.stats(now.subtract(const Duration(days: 7)));
    return InkWell(
      onTap: () => widget.onGo(_tMap),
      child: Column(children: [
        Row(children: [
          _stat('Doors today', '${today.doors}'),
          _stat('Talks', '${today.talks}'),
          _stat('Leads', '${today.leads}'),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          _stat('Doors, 7 days', '${week.doors}'),
          _stat('Talks', '${week.talks}'),
          _stat('Leads', '${week.leads}'),
        ]),
      ]),
    );
  }

  // ---------------------------------------------------------------- pieces

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  Widget _stat(String label, String value, {Color color = C.ink}) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: C.ink2)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: color)),
          ),
        ]),
      );

  Widget _list({required String empty, required List<_Row> rows, VoidCallback? more}) {
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text(empty, style: const TextStyle(color: C.muted)),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final r in rows.take(5)) r,
      if (rows.length > 5 || more != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: more,
            child: Text(rows.length > 5 ? 'See all ${rows.length}' : 'Open'),
          ),
        ),
    ]);
  }

  // ---------------------------------------------------------------- customize

  Future<void> _customize() async {
    final money = sales.allowed;
    final shown = [..._items];
    final hidden = [
      for (final t in DashTile.values)
        if ((money || !t.pricing) && (t != DashTile.cash || team.keepsBooks) && !shown.any((i) => i.tile == t)) DashItem(t),
    ];
    final r = await showDialog<Object>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Customize dashboard'),
          content: SizedBox(
            width: 480,
            height: 460,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Drag to reorder. Wide tiles span two columns.', style: TextStyle(color: C.ink2, fontSize: 13)),
              const SizedBox(height: 8),
              Expanded(
                child: ReorderableListView(
                  buildDefaultDragHandles: false,
                  onReorderItem: (a, b) => setD(() => shown.insert(b, shown.removeAt(a))),
                  footer: hidden.isEmpty
                      ? null
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 12, bottom: 4),
                            child: Text('More tiles', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                          for (final h in hidden)
                            ListTile(
                              dense: true,
                              leading: Icon(h.tile.icon, color: C.muted),
                              title: Text(h.tile.title),
                              trailing: IconButton(
                                tooltip: 'Add',
                                icon: const Icon(Icons.add_circle_outline_rounded, color: C.blue),
                                onPressed: () => setD(() {
                                  hidden.remove(h);
                                  shown.add(h);
                                }),
                              ),
                            ),
                        ]),
                  children: [
                    for (var n = 0; n < shown.length; n++)
                      ListTile(
                        key: ValueKey(shown[n].tile),
                        dense: true,
                        leading: ReorderableDragStartListener(
                          index: n,
                          child: const MouseRegion(cursor: SystemMouseCursors.grab, child: Icon(Icons.drag_indicator_rounded)),
                        ),
                        title: Text(shown[n].tile.title),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          Tooltip(
                            message: 'Wide',
                            child: Switch(
                              value: shown[n].wide,
                              onChanged: (v) => setD(() => shown[n] = DashItem(shown[n].tile, wide: v)),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remove',
                            icon: const Icon(Icons.remove_circle_outline_rounded, color: C.red),
                            onPressed: () => setD(() => hidden.insert(0, DashItem(shown.removeAt(n).tile))),
                          ),
                        ]),
                      ),
                  ],
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 'reset'), child: const Text('Reset to default')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, shown), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (r == 'reset') await _save(null);
    if (r is List<DashItem>) await _save(r);
  }
}

class _Card extends StatelessWidget {
  final DashTile tile;
  final Widget child;
  const _Card({required this.tile, required this.child});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(tile.icon, size: 18, color: C.blue),
            const SizedBox(width: 8),
            Expanded(child: Text(tile.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
          ]),
          const SizedBox(height: 10),
          child,
        ]),
      );
}

class _Row extends StatelessWidget {
  final String title, sub, trail;
  final Color trailColor;
  final VoidCallback? onTap;

  /// A small X at the end (follow-ups: dismiss with no follow-up).
  final VoidCallback? onDismiss;
  const _Row({required this.title, this.sub = '', this.trail = '', this.trailColor = C.ink2, this.onTap, this.onDismiss});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                cellText(title, bold: true),
                if (sub.isNotEmpty) cellText(sub, color: C.ink2),
              ]),
            ),
            if (trail.isNotEmpty) ...[
              const SizedBox(width: 10),
              Text(trail, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: trailColor)),
            ],
            if (onDismiss != null)
              IconButton(
                tooltip: 'Dismiss (no follow-up)',
                visualDensity: VisualDensity.compact,
                onPressed: onDismiss,
                icon: const Icon(Icons.close_rounded, size: 18, color: C.ink2),
              ),
          ]),
        ),
      );
}
