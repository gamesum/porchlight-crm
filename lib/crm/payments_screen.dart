import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer_screen.dart' show PageBar;
import 'invoice.dart';
import 'invoice_screen.dart';
import 'quote.dart';
import 'quote_screen.dart' show statusBadge;
import 'sales.dart';

/// Every online payment and where it stands, like the Stripe dashboard but
/// tied to invoices: clearing bank payments, failures, refunds, disputes.
/// Alerts on top; Check now compares Stripe with Porchlight on the spot.
class PaymentsScreen extends StatefulWidget {
  const PaymentsScreen({super.key});
  @override
  State<PaymentsScreen> createState() => _PaymentsScreenState();
}

class _PaymentsScreenState extends State<PaymentsScreen> {
  PayStatus? filter;
  bool checking = false;

  Future<void> _check() async {
    setState(() => checking = true);
    final m = ScaffoldMessenger.of(context);
    final (msg, err) = await sales.checkStripe();
    if (!mounted) return;
    setState(() => checking = false);
    snack(m, err ?? msg ?? 'Done.');
  }

  void _open(String invoiceId) {
    if (!sales.invoices.containsKey(invoiceId)) {
      snack(ScaffoldMessenger.of(context), 'That invoice is gone.');
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => InvoiceScreen(id: invoiceId)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: sales,
        builder: (context, _) {
          final all = sales.stripePays.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
          final list = filter == null ? all : all.where((p) => p.status == filter).toList();
          final alerts = sales.openAlerts;
          final clearing = all.where((p) => p.status == PayStatus.processing);
          return Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: Column(children: [
                PageBar('Payments',
                    action: team.runsCrm
                        ? TextButton.icon(
                            onPressed: checking ? null : _check,
                            icon: const Icon(Icons.sync_rounded, size: 20),
                            label: Text(checking ? 'Checking…' : 'Check Stripe now'),
                          )
                        : null),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                    children: [
                      for (final a in alerts) _alert(a),
                      if (clearing.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                              '${clearing.length} bank payment${clearing.length == 1 ? '' : 's'} clearing, '
                              '${money(clearing.fold(0, (s, p) => s + p.amount))} in all.',
                              style: const TextStyle(color: C.ink2)),
                        ),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        PillChip('All', on: filter == null, onTap: () => setState(() => filter = null)),
                        for (final s in PayStatus.values)
                          if (all.any((p) => p.status == s))
                            PillChip(s.label, on: filter == s, onTap: () => setState(() => filter = s)),
                      ]),
                      const SizedBox(height: 8),
                      if (list.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 24),
                          child: Text('No online payments yet. Card and bank payments on invoices show up here.',
                              style: TextStyle(color: C.muted)),
                        ),
                      for (final p in list)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          onTap: () => _open(p.invoiceId),
                          title: Text('${money(p.amount)} · ${p.customerName.isEmpty ? p.number : p.customerName}',
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text([
                            p.number,
                            p.method == 'bank' ? 'Bank' : 'Card',
                            fmtWhen(p.createdAt),
                            if (p.refunded > 0) 'refunded ${money(p.refunded)}',
                          ].where((s) => s.isNotEmpty).join(' · ')),
                          trailing: statusBadge(p.status.label, p.status.color),
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      );

  Widget _alert(PayAlert a) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        decoration: BoxDecoration(
          color: const Color(0xFFE5484D).withValues(alpha: 0.08),
          border: Border.all(color: const Color(0xFFE5484D).withValues(alpha: 0.4)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.only(top: 2, right: 10),
            child: Icon(Icons.warning_amber_rounded, color: Color(0xFFE5484D)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.title, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(a.body, style: const TextStyle(fontSize: 13.5)),
              const SizedBox(height: 2),
              Text(fmtWhen(a.at), style: const TextStyle(fontSize: 12, color: C.muted)),
              Row(children: [
                if (a.invoiceId.isNotEmpty)
                  TextButton(onPressed: () => _open(a.invoiceId), child: const Text('Open invoice')),
                TextButton(
                  onPressed: () async {
                    final m = ScaffoldMessenger.of(context);
                    final err = await sales.resolveAlert(a);
                    if (err != null) snack(m, err);
                  },
                  child: const Text('Mark handled'),
                ),
              ]),
            ]),
          ),
        ]),
      );
}
