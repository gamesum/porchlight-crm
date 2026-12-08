import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'invoice.dart';
import 'quote.dart';

/// The one-line status on a pipeline card: where this customer's paperwork
/// stands. The furthest along wins: an invoice beats a quote, a quote beats
/// an upcoming appointment. A draft quote reads "Quote ready", so the owner
/// can see whom they have priced but not yet sent it to. Null = nothing to say.
(String, Color)? cardStatus({
  List<Quote> quotes = const [],
  List<Invoice> invoices = const [],
  DateTime? apptAt,
  DateTime? now,
  int Function(String invoiceId)? clearing,
}) {
  final t = now ?? DateTime.now();
  final cl = clearing ?? (_) => 0;
  final inv = invoices.where((i) => i.status != InvoiceStatus.void_).toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  if (inv.isNotEmpty) {
    final open = inv.where((i) => i.status == InvoiceStatus.sent).toList();
    // Paid by bank, waiting to clear: not overdue, not paid yet either.
    if (open.any((i) => cl(i.id) > 0)) return ('Payment clearing', const Color(0xFFF59E0B));
    if (open.any((i) => i.overdue && i.balance > cl(i.id))) return ('Invoice overdue', const Color(0xFFE5484D));
    if (open.isNotEmpty) return ('Invoice sent', const Color(0xFFF59E0B));
    final paid = inv.fold(0, (s, i) => s + i.paid);
    // The whole job: the approved quote, else what the invoices add up to. A
    // paid deposit invoice is not the job paid in full.
    final won = quotes.where((q) => q.status == QuoteStatus.approved && q.options.isNotEmpty).toList();
    final job = won.isEmpty
        ? inv.fold(0, (s, i) => s + i.total)
        : won.fold(0, (s, q) => s + (q.chosenOption != null ? q.total(q.chosenOption!) : q.range.$2));
    if (paid > 0 && paid >= job) return ('Paid in full', const Color(0xFF0A7C66));
    if (paid > 0) return ('Deposit paid', const Color(0xFF0891B2));
    return ('Invoice ready', const Color(0xFF2563EB));
  }
  final qs = quotes.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  if (qs.isNotEmpty) {
    if (qs.any((q) => q.status == QuoteStatus.approved)) return ('Quote approved', const Color(0xFF0A7C66));
    final q = qs.first;
    switch (q.status) {
      case QuoteStatus.draft:
        return ('Quote ready', const Color(0xFF2563EB));
      case QuoteStatus.sent:
        return q.views > 0 || q.viewedAt != null
            ? ('Quote opened', const Color(0xFF7C3AED))
            : ('Quote sent', const Color(0xFFF59E0B));
      case QuoteStatus.declined:
        return ('Quote declined', const Color(0xFFE5484D));
      case QuoteStatus.approved:
        break;
    }
  }
  if (apptAt != null && apptAt.isAfter(t)) {
    return ('Appt ${DateFormat('MMM d, h:mm a').format(apptAt)}', const Color(0xFF0891B2));
  }
  return null;
}
