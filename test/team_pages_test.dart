import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/crm.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';
import 'package:porchlight/crm/sales.dart';
import 'package:porchlight/crm/team_pages.dart';

void main() {
  setUp(() {
    final now = DateTime.now();
    crm.customers
      ..clear()
      ..addAll({
        'a': Customer(id: 'a', first: 'Ann', ownerId: 'u1', nextStep: 'Send design', followUpAt: now.subtract(const Duration(hours: 2))),
        'b': Customer(id: 'b', first: 'Bo', ownerId: 'u2', nextStep: 'Call back', followUpAt: now.add(const Duration(days: 3))),
        'c': Customer(id: 'c', first: 'Cy', ownerId: 'u1', createdAt: now.subtract(const Duration(days: 60))),
      });
    crm.ready = true;
    sales.quotes
      ..clear()
      ..addAll({
        'q1': Quote(id: 'q1', customerId: 'a', ownerId: 'u1', status: QuoteStatus.approved, chosen: 0, sentAt: now,
            approvedAt: now, options: [QuoteOption(name: 'Front', lines: [QuoteLine(name: 'L', unit: 'ft', qty: 100, rate: 2500)])]),
        'q2': Quote(id: 'q2', customerId: 'b', ownerId: 'u1', status: QuoteStatus.sent, sentAt: now, options: [QuoteOption()]),
      });
    sales.invoices
      ..clear()
      ..addAll({
        'i1': Invoice(id: 'i1', customerId: 'a', ownerId: 'u1', payments: [Payment(amount: 125000, method: 'card', at: now)]),
      });
  });

  test('a rep\'s CRM numbers count only their own, inside the window', () {
    final week = DateTime.now().subtract(const Duration(days: 7));
    final n = crmNumbers('u1', week);
    expect(n.customers, 1, reason: 'Cy was added 60 days ago');
    expect(n.sent, 2);
    expect(n.won, 1);
    expect(n.sold, 250000);
    expect(n.collected, 125000);
    expect(crmNumbers('u1', null).customers, 2);
    expect(crmNumbers('u2', week).sold, 0);
  });

  testWidgets('tasks list groups overdue and coming up', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: TasksScreen())));
    expect(find.text('Overdue · 1'), findsOneWidget);
    expect(find.text('Coming up · 1'), findsOneWidget);
    expect(find.text('Send design'), findsOneWidget);
  });
}
