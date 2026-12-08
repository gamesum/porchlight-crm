import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/card_status.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';

void main() {
  final now = DateTime(2026, 11, 5, 12);
  Quote q(QuoteStatus s, {int views = 0, int ago = 0}) =>
      Quote(id: 'q$ago', customerId: 'c', status: s, views: views, updatedAt: now.subtract(Duration(days: ago)));
  Invoice i(InvoiceStatus s) => Invoice(id: 'i', customerId: 'c', status: s);
  Invoice paidInv(int total, int paid) => Invoice(id: 'p$total$paid', customerId: 'c', status: InvoiceStatus.paid,
      lines: [QuoteLine(name: 'x', qty: 1, rate: total)], payments: [Payment(amount: paid, method: 'card', at: now)]);

  test('a draft quote reads Quote ready', () {
    expect(cardStatus(quotes: [q(QuoteStatus.draft)], now: now)?.$1, 'Quote ready');
  });
  test('sent, opened, approved, declined', () {
    expect(cardStatus(quotes: [q(QuoteStatus.sent)], now: now)?.$1, 'Quote sent');
    expect(cardStatus(quotes: [q(QuoteStatus.sent, views: 2)], now: now)?.$1, 'Quote opened');
    expect(cardStatus(quotes: [q(QuoteStatus.declined), q(QuoteStatus.approved, ago: 3)], now: now)?.$1, 'Quote approved');
    expect(cardStatus(quotes: [q(QuoteStatus.declined)], now: now)?.$1, 'Quote declined');
  });
  test('the newest quote wins', () {
    expect(cardStatus(quotes: [q(QuoteStatus.sent, ago: 5), q(QuoteStatus.draft, ago: 1)], now: now)?.$1, 'Quote ready');
  });
  test('an invoice beats a quote; void invoices are ignored', () {
    expect(cardStatus(quotes: [q(QuoteStatus.approved)], invoices: [i(InvoiceStatus.sent)], now: now)?.$1, 'Invoice sent');
    expect(cardStatus(invoices: [paidInv(500, 500)], now: now)?.$1, 'Paid in full');
  });
  test('a paid deposit is not paid in full', () {
    final quote = Quote(id: 'q', customerId: 'c', status: QuoteStatus.approved, chosen: 0,
        options: [QuoteOption(name: 'A', lines: [QuoteLine(name: 'Lights', qty: 1, rate: 4000)])]);
    expect(cardStatus(quotes: [quote], invoices: [paidInv(2000, 2000)], now: now)?.$1, 'Deposit paid');
    expect(cardStatus(quotes: [quote], invoices: [paidInv(2000, 2000), paidInv(2000, 2000)], now: now)?.$1, 'Paid in full');
  });
  test('a bank payment clearing is not overdue', () {
    final late = Invoice(id: 'r', customerId: 'c', status: InvoiceStatus.sent, dueAt: DateTime(2026, 10, 1),
        lines: [QuoteLine(name: 'Balance', qty: 1, rate: 3000)]);
    expect(cardStatus(invoices: [late], now: now)?.$1, 'Invoice overdue');
    expect(cardStatus(invoices: [late], now: now, clearing: (_) => 3000)?.$1, 'Payment clearing');
    expect(cardStatus(quotes: [q(QuoteStatus.draft)], invoices: [i(InvoiceStatus.void_)], now: now)?.$1, 'Quote ready');
  });
  test('an upcoming appointment when there is no paperwork', () {
    expect(cardStatus(apptAt: DateTime(2026, 11, 7, 15), now: now)?.$1, 'Appt Nov 7, 3:00 PM');
    expect(cardStatus(apptAt: DateTime(2026, 11, 1), now: now), isNull);
    expect(cardStatus(now: now), isNull);
  });
  test('an itemized invoice charges only what is left', () {
    final quote = Quote(id: 'q', customerId: 'c', status: QuoteStatus.approved, chosen: 0,
        options: [QuoteOption(name: 'A', lines: [QuoteLine(name: 'Lights', qty: 1, rate: 417520)])]);
    expect(Invoice.itemized(quote).total, 417520);
    // Brandon: a $1,043.80 deposit paid twice.
    expect(Invoice.itemized(quote, billed: 208760).total, 208760);
  });
}
