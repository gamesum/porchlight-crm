import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show CustomerEditScreen;
import 'desk.dart';
import 'invoice.dart';
import 'invoice_screen.dart';
import 'payments_screen.dart';
import 'quote.dart';
import 'quote_screen.dart';
import 'sales.dart';

/// Every quote and every invoice in one place (the customer page only shows
/// that customer's). Tables on a computer, lists on a phone.

final _day = DateFormat('MMM d, y');

/// "3x · Oct 8" when the customer has opened the link, else a dash.
Widget _opened(int views, DateTime? at) => at == null
    ? cellText('', color: C.muted)
    : Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.visibility_outlined, size: 15, color: Color(0xFF0A7C66)),
        const SizedBox(width: 5),
        Flexible(child: cellText('${views}x · ${DateFormat('MMM d').format(at)}', color: C.ink2)),
      ]);

void _push(BuildContext context, Widget w) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));

/// A number with a caption, across the top of a list.
class _Kpi extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Kpi(this.label, this.value, {this.color = C.ink});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: C.line),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: C.ink2)),
            const SizedBox(height: 6),
            Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: color)),
          ]),
        ),
      );
}

Widget _kpis(List<Widget> k) => Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 14),
      child: Row(children: [
        for (var i = 0; i < k.length; i++) ...[if (i > 0) const SizedBox(width: 12), k[i]],
      ]),
    );

Widget _noAccess() => const Center(
      child: Padding(
        padding: EdgeInsets.all(28),
        child: Text('Quotes and invoices are for closers and managers.',
            textAlign: TextAlign.center, style: TextStyle(color: C.ink2)),
      ),
    );

/// Picks who a new quote is for.
Future<Customer?> pickCustomer(BuildContext context) => showDialog<Customer>(
      context: context,
      builder: (_) => const _CustomerPicker(),
    );

class _CustomerPicker extends StatefulWidget {
  const _CustomerPicker();
  @override
  State<_CustomerPicker> createState() => _CustomerPickerState();
}

class _CustomerPickerState extends State<_CustomerPicker> {
  String q = '';

  @override
  Widget build(BuildContext context) {
    final list = crm.all
        .where((c) => q.isEmpty || '${c.name} ${c.phone} ${c.email} ${c.fullAddress}'.toLowerCase().contains(q))
        .take(50)
        .toList();
    return AlertDialog(
      title: const Text('Quote for'),
      content: SizedBox(
        width: 460,
        height: 420,
        child: Column(children: [
          SearchField(
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Search customers'),
            onChanged: (v) => setState(() => q = v.trim().toLowerCase()),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: list.isEmpty
                ? const Center(child: Text('Nobody matches. Tap New customer below.', style: TextStyle(color: C.ink2)))
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) => ListTile(
                      title: Text(list[i].name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(list[i].fullAddress, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: StatusPill(list[i].stage.label, list[i].stage.color),
                      onTap: () => Navigator.pop(context, list[i]),
                    ),
                  ),
          ),
        ]),
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.person_add_alt_rounded),
          label: const Text('New customer'),
          // Create them here, then the quote opens for them.
          onPressed: () async {
            final nav = Navigator.of(context);
            final c = await nav.push(MaterialPageRoute<Customer>(
              builder: (_) => CustomerEditScreen(customer: Customer(id: '', source: 'other')),
            ));
            if (c != null) nav.pop(c);
          },
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      ],
    );
  }
}

// ---------------------------------------------------------------- quotes

class QuotesTab extends StatefulWidget {
  const QuotesTab({super.key});
  @override
  State<QuotesTab> createState() => _QuotesTabState();
}

class _QuotesTabState extends State<QuotesTab> {
  QuoteStatus? status;
  String q = '';
  final searchC = TextEditingController();

  @override
  void dispose() {
    searchC.dispose();
    super.dispose();
  }

  Future<void> _new() async {
    final c = await pickCustomer(context);
    if (c == null || !mounted) return;
    final saved = await Navigator.of(context).push(MaterialPageRoute<Quote>(
      builder: (_) => QuoteEditScreen(quote: QuoteEditScreen.blank(c)),
    ));
    if (saved != null && mounted) _push(context, QuoteScreen(id: saved.id));
  }

  /// What the quote is worth for totals: the picked option, else the dearest.
  static int _value(Quote x) => x.chosenOption != null ? x.total(x.chosenOption!) : x.range.$2;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([sales, crm]),
        builder: (context, _) {
          if (!sales.allowed) return _noAccess();
          final all = sales.quotes.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
          final list = all.where((x) {
            if (status != null && x.status != status) return false;
            if (q.isEmpty) return true;
            return '${x.number} ${x.customerName} ${x.ownerName}'.toLowerCase().contains(q.toLowerCase());
          }).toList();
          final open = all.where((x) => x.status == QuoteStatus.sent);
          final won = all.where((x) => x.status == QuoteStatus.approved);
          final decided = all.where((x) => x.status == QuoteStatus.approved || x.status == QuoteStatus.declined).length;
          final desk = isDesk(context);
          return Material(
            color: desk ? deskBg : Colors.white,
            child: Column(children: [
              DeskHeader(
                title: 'Quotes',
                subtitle: '${all.length} total',
                search: DeskSearch(
                  controller: searchC,
                  hint: 'Search by number, customer or rep',
                  onChanged: (v) => setState(() => q = v.trim()),
                ),
                actions: [
                  PopupMenuButton<QuoteStatus?>(
                    tooltip: 'Filter by status',
                    onSelected: (s) => setState(() => status = s),
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: null, child: Text('All')),
                      for (final s in QuoteStatus.values) PopupMenuItem(value: s, child: Text(s.label)),
                    ],
                    child: IgnorePointer(child: DeskButton(status?.label ?? 'All', Icons.filter_list_rounded, onPressed: () {})),
                  ),
                  DeskButton(desk ? 'New Quote' : 'New', Icons.add_rounded, primary: true, onPressed: _new),
                ],
              ),
              if (desk)
                _kpis([
                  _Kpi('Waiting on customer', '${open.length}  ·  ${money(open.fold(0, (s, x) => s + _value(x)))}',
                      color: QuoteStatus.sent.color),
                  _Kpi('Approved', '${won.length}  ·  ${money(won.fold(0, (s, x) => s + _value(x)))}',
                      color: QuoteStatus.approved.color),
                  _Kpi('Close rate', decided == 0 ? '-' : '${(won.length * 100 / decided).round()}%'),
                ]),
              Expanded(
                child: DeskTable<Quote>(
                  rows: list,
                  onTap: (x) => _push(context, QuoteScreen(id: x.id)),
                  empty: all.isEmpty ? 'No quotes yet. Click New Quote.' : 'Nothing matches.',
                  initialSort: desk ? 5 : 0,
                  initialAsc: !desk,
                  cols: desk
                      ? [
                          DeskCol('Number', sortBy: (x) => x.number, (x) => cellText(x.number, bold: true)),
                          DeskCol('Customer', flex: 3, sortBy: (x) => x.customerName.toLowerCase(),
                              (x) => cellText(x.customerName)),
                          DeskCol('Status', sortBy: (x) => x.status.index, (x) => StatusPill(x.status.label, x.status.color)),
                          DeskCol('Opened', sortBy: (x) => x.viewedAt ?? DateTime(0), (x) => _opened(x.views, x.viewedAt)),
                          DeskCol('Amount', alignEnd: true, sortBy: _value, (x) => cellText(x.rangeLabel, bold: true)),
                          DeskCol('Created', sortBy: (x) => x.createdAt, (x) => cellText(_day.format(x.createdAt), color: C.ink2)),
                          DeskCol('Rep', sortBy: (x) => x.ownerName, (x) => cellText(x.ownerName, color: C.ink2)),
                        ]
                      : [
                          DeskCol('Quote', flex: 3, (x) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                cellText(x.customerName, bold: true),
                                cellText('${x.number} · ${_day.format(x.createdAt)}', color: C.ink2),
                              ])),
                          DeskCol('', flex: 2, alignEnd: true, (x) => Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                cellText(x.rangeLabel, bold: true),
                                StatusPill(x.status.label, x.status.color),
                              ])),
                        ],
                ),
              ),
            ]),
          );
        },
      );
}

// ---------------------------------------------------------------- invoices

class InvoicesTab extends StatefulWidget {
  const InvoicesTab({super.key});
  @override
  State<InvoicesTab> createState() => _InvoicesTabState();
}

class _InvoicesTabState extends State<InvoicesTab> {
  /// null = all, 'overdue' = sent and past due, else a status id.
  String? filter;
  String q = '';
  final searchC = TextEditingController();

  @override
  void dispose() {
    searchC.dispose();
    super.dispose();
  }

  bool _keep(Invoice i) {
    if (filter == 'overdue' && !sales.isOverdue(i)) return false;
    if (filter != null && filter != 'overdue' && i.status.id != filter) return false;
    if (q.isEmpty) return true;
    return '${i.number} ${i.customerName} ${i.title}'.toLowerCase().contains(q.toLowerCase());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: sales,
        builder: (context, _) {
          if (!sales.allowed) return _noAccess();
          final all = sales.invoices.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
          final list = all.where(_keep).toList();
          final owed = all.where((i) => i.status == InvoiceStatus.sent);
          final late = owed.where(sales.isOverdue);
          final monthStart = DateTime(DateTime.now().year, DateTime.now().month);
          final collected = all
              .expand((i) => i.payments)
              .where((p) => !p.at.isBefore(monthStart))
              .fold(0, (s, p) => s + p.amount);
          final desk = isDesk(context);
          String filterLabel() => switch (filter) {
                null => 'All',
                'overdue' => 'Overdue',
                final f => InvoiceStatusX.parse(f).label,
              };
          return Material(
            color: desk ? deskBg : Colors.white,
            child: Column(children: [
              DeskHeader(
                title: 'Invoices',
                subtitle: desk ? 'From an approved quote, or New Invoice for work without one' : '',
                search: DeskSearch(
                  controller: searchC,
                  hint: 'Search by number, customer or title',
                  onChanged: (v) => setState(() => q = v.trim()),
                ),
                actions: [
                  PopupMenuButton<String?>(
                    tooltip: 'Filter',
                    onSelected: (s) => setState(() => filter = s),
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: null, child: Text('All')),
                      const PopupMenuItem(value: 'overdue', child: Text('Overdue')),
                      for (final s in InvoiceStatus.values) PopupMenuItem(value: s.id, child: Text(s.label)),
                    ],
                    child: IgnorePointer(child: DeskButton(filterLabel(), Icons.filter_list_rounded, onPressed: () {})),
                  ),
                  DeskButton(
                      sales.openAlerts.isEmpty ? 'Payments' : 'Payments (${sales.openAlerts.length})',
                      sales.openAlerts.isEmpty ? Icons.payments_outlined : Icons.warning_amber_rounded,
                      onPressed: () => _push(context, const PaymentsScreen())),
                  DeskButton(desk ? 'New Invoice' : 'New', Icons.add_rounded, primary: true, onPressed: () async {
                    final c = await pickCustomer(context);
                    if (c != null && context.mounted) await newInvoice(context, c);
                  }),
                ],
              ),
              if (desk)
                _kpis([
                  _Kpi('Outstanding', money(owed.fold(0, (s, i) => s + i.balance)), color: InvoiceStatus.sent.color),
                  _Kpi('Overdue', '${late.length}  ·  ${money(late.fold(0, (s, i) => s + i.balance))}',
                      color: late.isEmpty ? C.ink : InvoiceStatus.void_.color),
                  _Kpi('Collected this month', money(collected), color: InvoiceStatus.paid.color),
                ]),
              Expanded(
                child: DeskTable<Invoice>(
                  rows: list,
                  onTap: (i) => _push(context, InvoiceScreen(id: i.id)),
                  empty: all.isEmpty ? 'No invoices yet. Click New Invoice, or make one from an approved quote.' : 'Nothing matches.',
                  initialSort: desk ? 6 : 0,
                  initialAsc: !desk,
                  cols: desk
                      ? [
                          DeskCol('Number', sortBy: (i) => i.number, (i) => cellText(i.number, bold: true)),
                          DeskCol('Customer', flex: 3, sortBy: (i) => i.customerName.toLowerCase(),
                              (i) => cellText(i.customerName)),
                          DeskCol('Title', flex: 2, (i) => cellText(i.title, color: C.ink2)),
                          DeskCol('Status', sortBy: (i) => sales.isOverdue(i) ? -1 : i.status.index,
                              (i) => StatusPill(sales.invoicePill(i).$1, sales.invoicePill(i).$2)),
                          DeskCol('Total', alignEnd: true, sortBy: (i) => i.total, (i) => cellText(money(i.total))),
                          DeskCol('Balance', alignEnd: true, sortBy: (i) => i.balance,
                              (i) => cellText(money(i.balance), bold: i.balance > 0)),
                          DeskCol('Created', sortBy: (i) => i.createdAt, (i) => cellText(_day.format(i.createdAt), color: C.ink2)),
                          DeskCol('Opened', sortBy: (i) => i.viewedAt ?? DateTime(0), (i) => _opened(i.views, i.viewedAt)),
                          DeskCol('Due', sortBy: (i) => i.dueAt ?? DateTime(9999),
                              (i) => cellText(i.dueAt == null ? '' : _day.format(i.dueAt!), color: C.ink2)),
                        ]
                      : [
                          DeskCol('Invoice', flex: 3, (i) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                cellText(i.customerName, bold: true),
                                cellText('${i.number} · ${_day.format(i.createdAt)}', color: C.ink2),
                              ])),
                          DeskCol('', flex: 2, alignEnd: true, (i) => Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                cellText(money(i.balance), bold: true),
                                StatusPill(sales.invoicePill(i).$1, sales.invoicePill(i).$2),
                              ])),
                        ],
                ),
              ),
            ]),
          );
        },
      );
}
