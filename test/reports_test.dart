import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';
import 'package:porchlight/crm/reports_screen.dart';

void main() {
  final now = DateTime.now();
  final from = now.subtract(const Duration(days: 30));
  final old = now.subtract(const Duration(days: 200));
  QuoteOption opt(int cents) => QuoteOption(name: 'A', lines: [QuoteLine(name: 'x', unit: 'flat', qty: 1, rate: cents)]);

  test('totals, close rate, sources and the leaderboard', () {
    final r = Report.build(
      from: from,
      customers: [
        Customer(id: 'c1', source: 'door', ownerId: 's1', ownerName: 'Casey', createdAt: now),
        Customer(id: 'c2', source: 'door', ownerId: 's1', ownerName: 'Casey', createdAt: now),
        Customer(id: 'c3', source: 'referral', ownerId: 'boss', ownerName: 'Sam', createdAt: now),
        Customer(id: 'c4', source: 'web', ownerId: 'boss', ownerName: 'Sam', createdAt: old),
      ],
      quotes: [
        Quote(id: 'q1', customerId: 'c1', ownerId: 'boss', ownerName: 'Sam', status: QuoteStatus.approved,
            options: [opt(500000)], chosen: 0, sentAt: now, approvedAt: now),
        Quote(id: 'q2', customerId: 'c2', ownerId: 'boss', ownerName: 'Sam', status: QuoteStatus.declined,
            options: [opt(300000)], sentAt: now, updatedAt: now),
        Quote(id: 'q3', customerId: 'c3', ownerId: 'boss', ownerName: 'Sam', status: QuoteStatus.sent,
            options: [opt(200000)], sentAt: now),
        Quote(id: 'q4', customerId: 'c4', ownerId: 'boss', ownerName: 'Sam', status: QuoteStatus.approved,
            options: [opt(999900)], chosen: 0, sentAt: old, approvedAt: old),
      ],
      invoices: [
        Invoice(id: 'i1', customerId: 'c1', payments: [
          Payment(amount: 250000, method: 'card', at: now),
          Payment(amount: 1000, method: 'cash', at: old),
        ]),
      ],
    );
    expect(r.collected, 250000);
    expect(r.sold, 1);
    expect(r.soldValue, 500000);
    expect(r.decided, 2);
    expect(r.closeRate, 50);
    expect(r.quotesSent, 3);
    expect(r.newCustomers, 3);
    expect(r.sources['door'], (2, 1));
    expect(r.sources['referral'], (1, 0));
    expect(r.sources.containsKey('web'), isFalse);
    expect(r.reps.first.name, 'Sam');
    expect(r.reps.first.won, 1);
    expect(r.reps.first.quotes, 3);
    expect(r.reps.last.name, 'Casey');
    expect(r.reps.last.leads, 2);
  });

  test('qualified leads count by when they were marked, inside the period', () {
    final r = Report.build(
      from: from,
      to: now.add(const Duration(days: 1)),
      customers: [
        Customer(id: 'q1', source: 'meta', qualified: true, qualifiedAt: now, qualifiedByName: 'Sam', createdAt: old),
        Customer(id: 'q2', source: 'google', qualified: true, qualifiedAt: now.subtract(const Duration(days: 1)), createdAt: now),
        Customer(id: 'q3', source: 'meta', qualified: true, qualifiedAt: old, createdAt: old),
        Customer(id: 'q4', source: 'meta', qualified: true, qualifiedAt: now.add(const Duration(days: 3)), createdAt: now),
        Customer(id: 'q5', source: 'meta', createdAt: now),
      ],
      quotes: const [],
      invoices: const [],
    );
    expect(r.qualified.map((c) => c.id), ['q1', 'q2']);
  });
}
