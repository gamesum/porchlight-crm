import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer.dart';
import 'quote.dart' show money;
import 'sales.dart';

/// Money tab, managers and owners only: waive the card fee for this one
/// customer. Card fees they already paid (a deposit paid by card before the
/// waiver) are not refunded: they count toward what they still owe, usually
/// the final 50%, as a payment on that invoice. The record lives at
/// orgs/{org}/feeWaivers/{customerId}, written only by the cardFeeWaiver callable.
class FeeWaiverSection extends StatefulWidget {
  const FeeWaiverSection({super.key, required this.customer});
  final Customer customer;

  @override
  State<FeeWaiverSection> createState() => _FeeWaiverSectionState();
}

class _FeeWaiverSectionState extends State<FeeWaiverSection> {
  bool _busy = false;

  Future<void> _set(bool waive) async {
    final c = widget.customer;
    final ok = await confirm(
      context,
      waive ? 'Waive the card fee?' : 'Turn the card fee back on?',
      waive
          ? '${c.name.isEmpty ? 'This customer' : c.name} will pay by card at the plain price from now on. '
              'Any card fee they already paid (on the deposit, for example) comes off what they still owe, usually the final 50%.'
          : 'Their next card payment adds the card fee again. Fee credit already used stays on their invoices; credit not used yet is dropped.',
      yes: waive ? 'Waive fee' : 'Turn back on',
    );
    if (!ok || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('cardFeeWaiver', options: HttpsCallableOptions(timeout: const Duration(minutes: 2)))
          .call<Map<String, dynamic>>({'org': team.orgId, 'customerId': c.id, 'waive': waive});
      final d = Map<String, dynamic>.from(r.data);
      final applied = (d['applied'] as num? ?? 0).toInt();
      final pending = (d['pending'] as num? ?? 0).toInt();
      snack(m, [
        waive ? 'Card fee waived' : 'Card fee back on',
        if (applied > 0) '${money(applied)} in fees already paid credited',
        if (pending > 0) '${money(pending)} comes off their next invoice',
      ].join(' · '));
    } on FirebaseFunctionsException catch (e) {
      snack(m, e.message ?? 'Could not change the card fee.');
    } catch (_) {
      snack(m, 'Could not change the card fee. Check your connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final org = team.orgId;
    if (org == null || !team.isManager) return const SizedBox.shrink();
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.doc('orgs/$org/feeWaivers/${widget.customer.id}').snapshots(),
      builder: (context, snap) {
        final d = snap.data?.data();
        final waived = d?['waived'] == true;
        final pct = sales.settings.cardFeePct;
        // Nothing to waive and nothing waived: stay out of the way.
        if (!waived && pct <= 0) return const SizedBox.shrink();
        final by = d?['byName'] as String? ?? '';
        final pending = (d?['creditPending'] as num? ?? 0).toInt();
        final applied = (d?['creditApplied'] as num? ?? 0).toInt();
        final at = (d?['at'] as Timestamp?)?.toDate();
        return Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
            child: Row(children: [
              Icon(Icons.credit_card_off_outlined, color: waived ? C.green : C.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(waived ? 'Card fee waived' : 'Card fee ${_pct(pct)}%',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  Text(
                    waived
                        ? [
                            if (by.isNotEmpty) 'By $by',
                            if (at != null) fmtDay(at),
                            if (applied > 0) '${money(applied)} credited',
                            if (pending > 0) '${money(pending)} off their next invoice',
                          ].join(' · ')
                        : 'Added when they pay by card',
                    style: const TextStyle(fontSize: 13, color: C.ink2),
                  ),
                ]),
              ),
              if (_busy)
                const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              else
                TextButton(onPressed: () => _set(!waived), child: Text(waived ? 'Turn back on' : 'Waive fee')),
            ]),
          ),
        );
      },
    );
  }

  static String _pct(double p) => p == p.roundToDouble() ? p.toStringAsFixed(0) : '$p';
}
