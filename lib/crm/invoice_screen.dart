import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../auth.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show PageBar;
import 'email_screens.dart';
import 'invoice.dart';
import 'line_editor.dart';
import 'quote.dart';
import 'quote_screen.dart' show statusBadge;
import 'sales.dart';

/// An invoice with no quote behind it (a service call, a repair, a sale on
/// the spot). Starts from its first line, so backing out leaves nothing.
Future<void> newInvoice(BuildContext context, Customer c) async {
  final p = await pickPrice(context);
  if (p == null || !context.mounted) return;
  final r = await editLine(context, QuoteLine.from(p, qty: p.unit == 'ft' ? 0 : 1),
      canRemove: false, near: c.lat == null || c.lng == null ? null : (c.lat!, c.lng!), address: c.fullAddress);
  if (r is! LineSaved || !context.mounted) return;
  final s = sales.settings;
  final i = Invoice(
    id: '',
    customerId: c.id,
    customerName: c.name,
    title: r.line.name,
    lines: [r.line],
    taxPct: s.taxPct,
    dueAt: DateTime.now().add(Duration(days: s.invoiceDueDays)),
  );
  final m = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context);
  final err = await sales.saveInvoice(i);
  if (err != null) {
    snack(m, err);
    return;
  }
  nav.push(MaterialPageRoute<void>(builder: (_) => InvoiceScreen(id: i.id)));
}

/// One invoice: lines, payments, and getting paid.
class InvoiceScreen extends StatefulWidget {
  final String id;
  const InvoiceScreen({super.key, required this.id});
  @override
  State<InvoiceScreen> createState() => _InvoiceScreenState();
}

class _InvoiceScreenState extends State<InvoiceScreen> {
  bool charging = false;

  Future<void> _send(Invoice i, String how) async {
    final c = crm.customers[i.customerId];
    final org = team.orgId;
    if (c == null || org == null) return;
    // Do not disturb: nothing automatic goes to them; a send by hand asks first.
    if (c.paused &&
        !await confirm(context, 'Do not disturb is on',
            '${c.first.isEmpty ? 'This customer' : c.first} is paused: nothing automatic goes to them. Send this anyway?',
            yes: 'Send anyway')) {
      return;
    }
    if (!mounted) return;
    final link = i.linkFor(org);
    final company = team.orgName ?? 'Your Company';
    final hi = 'Hi ${c.first.isEmpty ? 'there' : c.first}';
    // Sent before: word it as a reminder (and it stands in for the automatic one).
    final again = i.sentAt != null;
    var words = '';
    if (how == 'text') {
      words = again
          ? '$hi, a friendly reminder that ${money(i.balance)} is due on your $company invoice: $link'
          : '$hi, here is your $company invoice for ${money(i.balance)}: $link';
      await openSms(c.telDigits, words);
    } else if (how == 'email') {
      final sent = await Navigator.of(context).push(MaterialPageRoute<bool>(
        builder: (_) => EmailComposeScreen(
          customer: c,
          subject: again ? 'Reminder: invoice ${i.number} from $company' : '$company invoice ${i.number}',
          body: again
              ? '$hi,\n\nA friendly reminder that ${money(i.balance)} is due on invoice ${i.number}. You can view and '
                  'pay it here:\n\n$link\n\nThank you!\n${team.me?.name ?? company}'
              : '$hi,\n\nYour invoice for ${money(i.balance)} is here:\n\n$link\n\nThank you!\n${team.me?.name ?? company}',
        ),
      ));
      if (sent != true) return;
    } else {
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) snack(ScaffoldMessenger.of(context), 'Link copied.');
    }
    await sales.markInvoiceSent(i, how, body: words);
  }

  /// In person: opens Stripe's card page for the balance on this device, so
  /// the rep or customer types the card (or uses Apple / Google Pay). The card
  /// never touches Porchlight; Stripe's webhook records the payment here.
  Future<void> _charge(Invoice i) async {
    final m = ScaffoldMessenger.of(context);
    final org = team.orgId;
    if (org == null || charging) return;
    if (i.balance < 50) {
      snack(m, 'Card payments need at least \$0.50 due.');
      return;
    }
    setState(() => charging = true);
    try {
      // The card page only takes invoices that have gone out.
      if (i.status == InvoiceStatus.draft) {
        i
          ..status = InvoiceStatus.sent
          ..sentAt ??= DateTime.now();
        final err = await sales.saveInvoice(i);
        if (err != null) {
          snack(m, err);
          return;
        }
      }
      final r = await http.post(Uri.parse('$publicBase/api/pay'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'o': org, 'id': i.id, 't': i.token, 'method': 'card'}));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final url = j['url'] as String?;
      if (r.statusCode != 200 || url == null) {
        snack(m, j['error'] as String? ?? 'Could not start the card payment.');
        return;
      }
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      snack(m, 'When the card goes through, this invoice shows the payment.');
    } catch (_) {
      snack(m, 'Could not start the card payment. Check your connection.');
    } finally {
      if (mounted) setState(() => charging = false);
    }
  }

  Future<void> _pay(Invoice i) async {
    final amtC = TextEditingController(text: (i.balance / 100).toStringAsFixed(2));
    final noteC = TextEditingController();
    var method = 'card';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Record a payment'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: amtC,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$ '),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final m in payMethods)
                  PillChip(payMethodLabel(m), on: method == m, onTap: () => set(() => method = m)),
              ]),
              const SizedBox(height: 12),
              TextField(controller: noteC, decoration: const InputDecoration(labelText: 'Note (check #, last 4)')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Record')),
          ],
        ),
      ),
    );
    final amount = parseMoney(amtC.text) ?? 0;
    final note = noteC.text.trim();
    amtC.dispose();
    noteC.dispose();
    if (ok != true || amount <= 0 || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final held = Payment.holds(method);
    final err = await sales.recordPayment(
        i,
        Payment(
            amount: amount, method: method, note: note, at: DateTime.now(),
            held: held, by: held ? (Auth.instance.user?.uid ?? '') : '', byName: held ? (team.me?.name ?? '') : ''));
    snack(m, err ?? 'Payment recorded.');
  }

  /// Every online payment on the invoice and what happened to it, from Stripe.
  Widget _history(List<StripePay> pays) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Online payments', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          for (final p in pays) ...[
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: Text('${money(p.amount)} by ${p.method == 'bank' ? 'bank' : 'card'}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              statusBadge(p.status.label, p.status.color),
            ]),
            for (final e in p.events)
              Padding(
                padding: const EdgeInsets.only(top: 3, left: 2),
                child: Text('${fmtWhen(e.at)} · ${e.note.isEmpty ? e.status.label : e.note}',
                    style: const TextStyle(fontSize: 12.5, color: C.ink2)),
              ),
          ],
        ]),
      );

  Future<void> _unpay(Invoice i, Payment p) async {
    final online = p.note.contains('Stripe');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Remove ${money(p.amount)} payment?'),
        content: Text(online
            ? 'This came through Stripe. Removing it here does not refund the customer; do that in Stripe.'
            : 'The invoice shows that amount as due again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final err = await sales.removePayment(i, p);
    snack(m, err ?? 'Payment removed.');
  }

  /// Title, discount, tax and due date. Mostly for invoices made without a quote.
  Future<void> _details(Invoice i) async {
    final titleC = TextEditingController(text: i.title);
    final discC = TextEditingController(text: i.discount == 0 ? '' : (i.discount / 100).toStringAsFixed(2));
    final taxC = TextEditingController(text: i.taxPct == 0 ? '' : fmtQty(i.taxPct));
    var due = i.dueAt;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Invoice details'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: titleC, decoration: const InputDecoration(labelText: 'Title')),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: discC,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Discount', prefixText: '\$ '),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: taxC,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Sales tax', suffixText: '%'),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_outlined),
                title: Text(due == null ? 'No due date' : 'Due ${fmtDay(due!)}'),
                trailing: const Text('Change', style: TextStyle(color: C.blue)),
                onTap: () async {
                  final now = DateTime.now();
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: due ?? now,
                    firstDate: now.subtract(const Duration(days: 365)),
                    lastDate: now.add(const Duration(days: 365)),
                  );
                  if (d != null) set(() => due = d);
                },
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final title = titleC.text.trim(), disc = parseMoney(discC.text) ?? 0, tax = double.tryParse(taxC.text.trim()) ?? 0;
    titleC.dispose();
    discC.dispose();
    taxC.dispose();
    if (ok != true || !mounted) return;
    i
      ..title = title
      ..discount = disc.clamp(0, i.subtotal)
      ..taxPct = tax.clamp(0, 20)
      ..dueAt = due;
    final m = ScaffoldMessenger.of(context);
    final err = await sales.saveInvoice(i);
    if (err != null) snack(m, err);
  }

  Future<void> _addLine(Invoice i) async {
    final p = await pickPrice(context);
    if (p == null || !mounted) return;
    final r = await editLine(context, QuoteLine.from(p, qty: p.unit == 'ft' ? 0 : 1), canRemove: false);
    if (r is LineSaved) {
      i.lines.add(r.line);
      await sales.saveInvoice(i);
    }
  }

  Future<void> _editLine(Invoice i, int n) async {
    final r = await editLine(context, i.lines[n]);
    if (r is LineSaved) i.lines[n] = r.line;
    if (r is LineRemoved) i.lines.removeAt(n);
    if (r != null) await sales.saveInvoice(i);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: sales,
        builder: (context, _) {
          final i = sales.invoices[widget.id];
          if (i == null) {
            return const Scaffold(
                body: SafeArea(child: Column(children: [PageBar('Invoice'), EmptyState('This invoice is gone.')])));
          }
          final c = crm.customers[i.customerId];
          final open = i.status != InvoiceStatus.paid && i.status != InvoiceStatus.void_;
          final online = sales.paysFor(i.id);
          final clearing = online.where((p) => p.status == PayStatus.processing).toList();
          final clearingSum = clearing.fold(0, (s, p) => s + p.amount);
          // What is left once the bank payments clearing now land.
          final due = (i.balance - clearingSum).clamp(0, i.balance);
          final status = clearing.isNotEmpty && open
              ? ('Clearing', PayStatus.processing.color)
              : sales.isOverdue(i)
                  ? ('Overdue', const Color(0xFFE5484D))
                  : (i.status.label, i.status.color);
          return Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: Column(children: [
                PageBar('Invoice ${i.number}'),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(i.customerName,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
                        statusBadge(status.$1, status.$2),
                      ]),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (i.title.isNotEmpty) i.title,
                          if (i.dueAt != null) 'Due ${fmtDay(i.dueAt!)}',
                          if (i.paidAt != null) 'Paid ${fmtDay(i.paidAt!)}',
                        ].join(' · '),
                        style: const TextStyle(fontSize: 13, color: C.muted),
                      ),
                      if (open)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => _details(i),
                            icon: const Icon(Icons.tune_rounded, size: 18),
                            label: const Text('Title, discount, tax, due date'),
                          ),
                        ),
                      const SizedBox(height: 10),
                      if (open)
                        reorderableRows(
                          i.lines,
                          onMove: (a, b) {
                            reorder(i.lines, a, b);
                            sales.saveInvoice(i);
                          },
                          row: (n) => LineRow(i.lines[n],
                              lead: i.lines.length > 1 ? dragGrip(n) : null, onTap: () => _editLine(i, n)),
                        )
                      else
                        for (final l in i.lines) LineRow(l),
                      if (open)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => _addLine(i),
                            icon: const Icon(Icons.add_rounded, size: 20),
                            label: const Text('Add line'),
                          ),
                        ),
                      const Divider(color: C.line),
                      if (i.discount > 0) sumRow('Discount', '−${money(i.discount)}'),
                      if (i.taxPct > 0) sumRow('Tax (${fmtQty(i.taxPct)}%)', money(i.tax)),
                      sumRow('Total', money(i.total), bold: true),
                      for (final p in i.payments)
                        Row(children: [
                          Expanded(
                            child: sumRow(
                                '${p.amount < 0 ? 'Refunded' : 'Paid'} ${fmtDay(p.at)} · ${payMethodLabel(p.method)}${p.note.isEmpty ? '' : ' · ${p.note}'}',
                                p.amount < 0 ? '+${money(-p.amount)}' : '−${money(p.amount)}'),
                          ),
                          if (team.runsCrm && i.status != InvoiceStatus.void_)
                            IconButton(
                              tooltip: 'Remove payment',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.close_rounded, size: 18, color: C.ink2),
                              onPressed: () => _unpay(i, p),
                            ),
                        ]),
                      for (final p in clearing)
                        sumRow('Bank payment clearing since ${fmtDay(p.createdAt)}', '−${money(p.amount)}'),
                      sumRow('Balance due', money(i.balance), bold: true),
                      if (clearing.isNotEmpty && open)
                        Container(
                          margin: const EdgeInsets.only(top: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: PayStatus.processing.color.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                              '${money(clearingSum)} by bank is clearing. Bank payments take up to 4 business days; '
                              'this invoice shows Paid once it lands.'
                              '${due < 50 ? ' The customer cannot start another payment meanwhile.' : ' ${money(due)} is left after it.'}',
                              style: const TextStyle(fontSize: 13.5)),
                        ),
                      if (online.isNotEmpty) _history(online),
                      const SizedBox(height: 18),
                      if (open) ...[
                        PrimaryButton(charging ? 'Opening card page…' : 'Enter a card',
                            onTap: charging || due < 50 ? null : () => _charge(i)),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => _pay(i),
                          icon: const Icon(Icons.payments_outlined),
                          label: const Text('Record cash, check or other payment'),
                        ),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (c?.telDigits ?? '').isEmpty ? null : () => _send(i, 'text'),
                              icon: const Icon(Icons.sms_outlined),
                              label: const Text('Text'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (c?.hasEmail ?? false) ? () => _send(i, 'email') : null,
                              icon: const Icon(Icons.mail_outline_rounded),
                              label: const Text('Email'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _send(i, 'copy'),
                              icon: const Icon(Icons.link_rounded),
                              label: const Text('Link'),
                            ),
                          ),
                        ]),
                        // What the customer sees, without counting as their open.
                        Center(
                          child: TextButton.icon(
                            onPressed: team.orgId == null
                                ? null
                                : () => launchUrl(Uri.parse('${i.linkFor(team.orgId!)}&preview=1'),
                                    mode: LaunchMode.externalApplication),
                            icon: const Icon(Icons.visibility_outlined),
                            label: const Text('Preview as customer'),
                          ),
                        ),
                        Center(
                          child: TextButton(
                            onPressed: () {
                              i.status = InvoiceStatus.void_;
                              sales.saveInvoice(i);
                            },
                            child: const Text('Void invoice', style: TextStyle(color: C.red)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      );
}
