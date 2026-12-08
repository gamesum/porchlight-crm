import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'quote.dart';

enum InvoiceStatus { draft, sent, paid, void_ }

extension InvoiceStatusX on InvoiceStatus {
  String get id => this == InvoiceStatus.void_ ? 'void' : name;
  String get label => switch (this) {
        InvoiceStatus.draft => 'Draft',
        InvoiceStatus.sent => 'Sent',
        InvoiceStatus.paid => 'Paid',
        InvoiceStatus.void_ => 'Void',
      };
  Color get color => switch (this) {
        InvoiceStatus.draft => const Color(0xFF8E98A6),
        InvoiceStatus.sent => const Color(0xFFF59E0B),
        InvoiceStatus.paid => const Color(0xFF0A7C66),
        InvoiceStatus.void_ => const Color(0xFFE5484D),
      };
  static InvoiceStatus parse(String? s) =>
      InvoiceStatus.values.firstWhere((e) => e.id == s, orElse: () => InvoiceStatus.draft);
}

const payMethods = ['card', 'bank', 'cash', 'check', 'venmo', 'financing', 'other'];
String payMethodLabel(String m) => switch (m) {
      'card' => 'Card',
      'bank' => 'Bank (ACH)',
      'cash' => 'Cash',
      'venmo' => 'Venmo',
      'check' => 'Check',
      'financing' => 'Financing',
      _ => 'Other',
    };

class Payment {
  final int amount;
  final String method, note;
  final DateTime at;

  /// Cash or a check someone has in hand and still has to take to the bank
  /// (recorded from 2026-11-21 on; older ones are taken as deposited). Who
  /// took it: [by] / [byName]. Deposits are orgs/{org}/cashDeposited.
  final bool held;
  final String by, byName;
  const Payment({required this.amount, required this.method, required this.at, this.note = '', this.held = false, this.by = '', this.byName = ''});

  /// Cash and checks are held until they are deposited.
  static bool holds(String method) => method == 'cash' || method == 'check';

  /// This payment on invoice [invoiceId], as cashDeposited keys it.
  String keyOn(String invoiceId) => '${invoiceId}_${at.millisecondsSinceEpoch}';

  Map<String, dynamic> toJson() => {
        'amount': amount, 'method': method, 'note': note, 'at': Timestamp.fromDate(at),
        if (held) ...{'held': true, 'by': by, 'byName': byName},
      };
  factory Payment.fromJson(Map<String, dynamic> j) => Payment(
        amount: (j['amount'] as num? ?? 0).toInt(),
        method: j['method'] as String? ?? 'other',
        note: j['note'] as String? ?? '',
        at: (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
        held: j['held'] == true,
        by: j['by'] as String? ?? '',
        byName: j['byName'] as String? ?? '',
      );
}

DateTime? _t(Object? v) => v is Timestamp ? v.toDate() : null;

/// A bill, at orgs/{org}/invoices/{id}. Usually made from an approved quote:
/// a deposit invoice, then the balance after install.
class Invoice {
  String id, number, customerId, customerName, quoteId, ownerId, ownerName, token, title, message;
  InvoiceStatus status;
  List<QuoteLine> lines;
  int discount;
  double taxPct;
  List<Payment> payments;
  DateTime createdAt, updatedAt;
  DateTime? dueAt, sentAt, paidAt;

  /// Last time someone sent it again by hand. A reminder sent by hand stands
  /// in for the automatic one (runAutomations skips it).
  DateTime? remindedAt;

  /// Customer opens of the link; written only by publicInvoice.
  int views;
  DateTime? viewedAt;

  Invoice({
    required this.id,
    required this.customerId,
    this.number = '',
    this.customerName = '',
    this.quoteId = '',
    this.ownerId = '',
    this.ownerName = '',
    String? token,
    this.title = '',
    this.message = '',
    this.status = InvoiceStatus.draft,
    List<QuoteLine>? lines,
    this.discount = 0,
    this.taxPct = 0,
    List<Payment>? payments,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.dueAt,
    this.sentAt,
    this.paidAt,
    this.remindedAt,
    this.views = 0,
    this.viewedAt,
  })  : token = token ?? newToken(),
        lines = lines ?? [],
        payments = payments ?? [],
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  int get subtotal => lines.fold(0, (s, l) => s + l.total);
  int get taxable => max(0, subtotal - discount);
  int get tax => (taxable * taxPct / 100).round();
  int get total => taxable + tax;
  int get paid => payments.fold(0, (s, p) => s + p.amount);
  int get balance => max(0, total - paid);
  bool get overdue => status == InvoiceStatus.sent && dueAt != null && dueAt!.isBefore(DateTime.now());

  String linkFor(String org) => '$publicBase/i?o=$org&id=$id&t=$token';

  /// The deposit, or what is left after it, for the option the customer
  /// picked. Tax is already inside the quote's total, so these carry none.
  /// [billed]: what the quote's other invoices already cover (see
  /// Sales.billedOn); the balance is what is left after it, so a deposit paid
  /// twice comes off once each time.
  factory Invoice.fromQuote(Quote q, {required bool deposit, int dueDays = 7, int? billed}) {
    final o = q.chosenOption!;
    final total = q.total(o), dep = q.deposit(o);
    final before = billed ?? dep;
    final amount = deposit ? dep : max(0, total - before);
    final what = deposit ? q.depositLabel : (q.hasDeposit || before > 0 ? 'Balance' : 'Total');
    final note = !deposit && billed != null && billed > 0 ? ' · ${money(total)} less ${money(billed)} already paid or billed' : '';
    return Invoice(
      id: '',
      customerId: q.customerId,
      customerName: q.customerName,
      quoteId: q.id,
      title: '$what · ${o.name}',
      lines: [QuoteLine(name: '$what · ${o.name}', description: 'Quote ${q.number}$note', unit: 'flat', qty: 1, rate: amount)],
      dueAt: DateTime.now().add(Duration(days: deposit ? 0 : dueDays)),
    );
  }

  /// Every line of the chosen option, itemized, with its discount (its own
  /// and the quote's) and tax.
  /// [billed]: what the quote's other invoices already cover (Sales.billedOn),
  /// taken off as its own line so the customer only pays the rest.
  factory Invoice.itemized(Quote q, {int dueDays = 7, int? billed}) {
    final o = q.chosenOption!;
    final tax = q.taxPct;
    // The credit comes off before tax, sized so the total drops by [billed].
    final credit = billed == null || billed <= 0 ? 0 : (billed / (1 + tax / 100)).round();
    return Invoice(
      id: '',
      customerId: q.customerId,
      customerName: q.customerName,
      quoteId: q.id,
      title: o.name,
      // Add-ons go after the discount; the invoice discount applies to the
      // whole subtotal, so fold them in as their own lines and keep the
      // option's discount unchanged.
      lines: [
        for (final l in o.lines) l.copy(),
        for (final i in {...q.picked})
          if (i >= 0 && i < q.addons.length) q.addons[i].copy(),
        if (credit > 0)
          QuoteLine(name: 'Less already paid or billed', description: 'Quote ${q.number}', unit: 'flat', qty: 1, rate: -credit),
      ],
      discount: q.discountOf(o),
      taxPct: q.taxPct,
      dueAt: DateTime.now().add(Duration(days: dueDays)),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        'customerId': customerId,
        'customerName': customerName,
        'quoteId': quoteId,
        'ownerId': ownerId,
        'ownerName': ownerName,
        'token': token,
        'title': title,
        'message': message,
        'status': status.id,
        'lines': [for (final l in lines) l.toJson()],
        'discount': discount,
        'taxPct': taxPct,
        'payments': [for (final p in payments) p.toJson()],
        // Kept in the doc so the public page and reports need no math.
        'total': total,
        'paid': paid,
        'dueAt': dueAt == null ? null : Timestamp.fromDate(dueAt!),
        'sentAt': sentAt == null ? null : Timestamp.fromDate(sentAt!),
        'paidAt': paidAt == null ? null : Timestamp.fromDate(paidAt!),
        if (remindedAt != null) 'remindedAt': Timestamp.fromDate(remindedAt!),
      };

  factory Invoice.fromJson(Map<String, dynamic> j) => Invoice(
        id: j['id'] as String? ?? '',
        number: j['number'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        customerName: j['customerName'] as String? ?? '',
        quoteId: j['quoteId'] as String? ?? '',
        ownerId: j['ownerId'] as String? ?? '',
        ownerName: j['ownerName'] as String? ?? '',
        token: j['token'] as String?,
        title: j['title'] as String? ?? '',
        message: j['message'] as String? ?? '',
        status: InvoiceStatusX.parse(j['status'] as String?),
        lines: [for (final l in (j['lines'] as List? ?? const [])) QuoteLine.fromJson(Map<String, dynamic>.from(l as Map))],
        discount: (j['discount'] as num? ?? 0).toInt(),
        taxPct: (j['taxPct'] as num? ?? 0).toDouble(),
        payments: [
          for (final p in (j['payments'] as List? ?? const [])) Payment.fromJson(Map<String, dynamic>.from(p as Map))
        ],
        createdAt: _t(j['createdAt']),
        updatedAt: _t(j['updatedAt']),
        dueAt: _t(j['dueAt']),
        sentAt: _t(j['sentAt']),
        paidAt: _t(j['paidAt']),
        remindedAt: _t(j['remindedAt']),
        views: (j['views'] as num? ?? 0).toInt(),
        viewedAt: _t(j['viewedAt']),
      );

  Invoice copy() => Invoice.fromJson({...toJson(), 'createdAt': Timestamp.fromDate(createdAt)});
}

/// Where an online (Stripe) payment stands. Bank payments sit at processing
/// for up to 4 business days before they clear.
enum PayStatus { processing, succeeded, failed, canceled, refunded, partiallyRefunded, disputed, lost }

extension PayStatusX on PayStatus {
  String get id => this == PayStatus.partiallyRefunded ? 'partially_refunded' : name;
  String get label => switch (this) {
        PayStatus.processing => 'Clearing',
        PayStatus.succeeded => 'Paid',
        PayStatus.failed => 'Failed',
        PayStatus.canceled => 'Canceled',
        PayStatus.refunded => 'Refunded',
        PayStatus.partiallyRefunded => 'Part refunded',
        PayStatus.disputed => 'Disputed',
        PayStatus.lost => 'Dispute lost',
      };
  Color get color => switch (this) {
        PayStatus.processing => const Color(0xFFF59E0B),
        PayStatus.succeeded => const Color(0xFF0A7C66),
        PayStatus.failed || PayStatus.lost || PayStatus.disputed => const Color(0xFFE5484D),
        _ => const Color(0xFF8E98A6),
      };
  static PayStatus parse(String? s) =>
      PayStatus.values.firstWhere((e) => e.id == s, orElse: () => PayStatus.processing);
}

/// One online payment, at orgs/{org}/stripePayments/{payment intent}. Written
/// only by the server (stripeWebhook, stripeCheck).
class StripePay {
  final String id, invoiceId, number, customerId, customerName, method;
  final PayStatus status;
  final int amount, fee, refunded;
  final DateTime createdAt;
  final List<({DateTime at, PayStatus status, String note})> events;
  const StripePay({
    required this.id,
    required this.invoiceId,
    required this.number,
    required this.customerId,
    required this.customerName,
    required this.method,
    required this.status,
    required this.amount,
    required this.fee,
    required this.refunded,
    required this.createdAt,
    required this.events,
  });

  factory StripePay.fromJson(Map<String, dynamic> j) => StripePay(
        id: j['id'] as String? ?? '',
        invoiceId: j['invoiceId'] as String? ?? '',
        number: j['number'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        customerName: j['customerName'] as String? ?? '',
        method: j['method'] as String? ?? 'card',
        status: PayStatusX.parse(j['status'] as String?),
        amount: (j['amount'] as num? ?? 0).toInt(),
        fee: (j['fee'] as num? ?? 0).toInt(),
        refunded: (j['refunded'] as num? ?? 0).toInt(),
        createdAt: _t(j['createdAt']) ?? DateTime.now(),
        events: [
          for (final e in (j['events'] as List? ?? const []))
            if (e is Map)
              (
                at: _t(e['at']) ?? DateTime.now(),
                status: PayStatusX.parse(e['status'] as String?),
                note: e['note'] as String? ?? '',
              )
        ]..sort((a, b) => a.at.compareTo(b.at)),
      );
}

/// Something about payments a manager should look at, at
/// orgs/{org}/paymentAlerts/{id}.
class PayAlert {
  final String id, kind, title, body, invoiceId, customerId;
  final bool resolved;
  final DateTime at;
  const PayAlert({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.invoiceId,
    required this.customerId,
    required this.resolved,
    required this.at,
  });

  factory PayAlert.fromJson(Map<String, dynamic> j) => PayAlert(
        id: j['id'] as String? ?? '',
        kind: j['kind'] as String? ?? '',
        title: j['title'] as String? ?? '',
        body: j['body'] as String? ?? '',
        invoiceId: j['invoiceId'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        resolved: j['resolved'] == true,
        at: _t(j['at']) ?? DateTime.now(),
      );
}
