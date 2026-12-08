import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/analytics_model.dart';

/// Checked against the 2026 season spreadsheet (Jobs and Season tabs).
void main() {
  final from = DateTime(2026, 9, 1), to = DateTime(2026, 12, 1);

  test('a job prices out like the spreadsheet (Brandon, 205 ft)', () {
    // Spreadsheet: $4,175.20; track+lights $965.55; controller $130.12;
    // commission $417.52; workers' comp $75; 47.9 h for $1,064.50;
    // profit after the $415.50 lead cost share: $1,107.01.
    final s = AnSettings.defaults()..laborRate = 1064.5 / 47.9;
    final a = Analytics.compute(
      from: from,
      to: to,
      settings: s,
      leads: [AnLead(id: 'b', name: 'Brandon', createdAt: DateTime(2026, 10, 26))],
      quotes: [
        AnQuote(id: 'q', customerId: 'b', status: 'approved', approvedAt: DateTime(2026, 10, 27), total: 417520, feet: 205)
      ],
      jobMinutes: {'b': (47.9 * 60).round()},
    );
    final j = a.jobs.single;
    expect(j.materials, 96555 + 13012);
    expect(j.commission, 41752);
    expect(j.workersComp, 7500);
    expect(j.labor, closeTo(106450, 2));
    expect(j.laborEstimated, isFalse);
    expect(j.grossProfit - 41550, closeTo(110701, 3));
  });

  test('ad spend: lead payments by qualified date plus the daily budget', () {
    final s = AnSettings.defaults(); // Facebook $50/day from Oct 22
    final a = Analytics.compute(
      from: from,
      to: DateTime(2026, 11, 27), // through Nov 26: 36 days, like the Season tab
      settings: s,
      leads: [
        for (var i = 0; i < 20; i++)
          AnLead(
              id: 'l$i',
              createdAt: DateTime(2026, 11, 1),
              qualified: true,
              qualifiedAt: DateTime(2026, 11, 25),
              qualifiedAmount: 147),
        AnLead(
            id: 'old', createdAt: DateTime(2026, 8, 1), qualified: true, qualifiedAt: DateTime(2026, 8, 2), qualifiedAmount: 147),
      ],
      quotes: const [],
    );
    expect(a.facebook, 36 * 5000);
    expect(a.conversionLab, 20 * 14700); // the August one is outside the window
    expect(a.appointments, 20);
    expect(a.adSpend, 36 * 5000 + 20 * 14700);
    expect(a.costPerAppointment, ((36 * 5000 + 20 * 14700) / 20).round());
  });

  test('CAC, LTV and LTV:CAC', () {
    final s = AnSettings.defaults()
      ..facebookPerDay = 0
      ..laborRate = 20
      ..referralsPerCustomer = 0.5;
    final a = Analytics.compute(
      from: from,
      to: to,
      settings: s,
      leads: [
        AnLead(
            id: 'a', createdAt: DateTime(2026, 10, 1), qualified: true, qualifiedAt: DateTime(2026, 10, 2), qualifiedAmount: 200),
        AnLead(
            id: 'b', createdAt: DateTime(2026, 10, 1), qualified: true, qualifiedAt: DateTime(2026, 10, 2), qualifiedAmount: 200),
      ],
      quotes: [
        AnQuote(
            id: 'qa',
            customerId: 'a',
            status: 'approved',
            approvedAt: DateTime(2026, 10, 3),
            total: 300000,
            feet: 100,
            controllers: 1),
        AnQuote(id: 'qb', customerId: 'b', status: 'declined', decidedAt: DateTime(2026, 10, 3), total: 300000, feet: 100),
      ],
      jobMinutes: {'a': 20 * 60},
    );
    // Job: 3000 - (471 + 130.12) - 400 labor - 300 commission - 75 = 1623.88
    expect(a.won, 1);
    expect(a.closeRate, 0.5);
    expect(a.avgGrossProfit, 162388);
    expect(a.cac, 40000); // $400 of leads for one job
    expect(a.ltv, (162388 * 1.5).round()); // plus half a referred job
    expect(a.ltvToCac, closeTo(162388 * 1.5 / 40000, 1e-9));
    expect(ltvHealth(a.ltvToCac!), Health.good);
    expect(a.paybackShare, closeTo(40000 / 162388, 1e-9));
  });

  test('a job without clocked hours is estimated from the others per 100 ft', () {
    final s = AnSettings.defaults()..laborRate = 20;
    final a = Analytics.compute(
      from: from,
      to: to,
      settings: s,
      leads: const [],
      quotes: [
        AnQuote(id: '1', customerId: 'x', status: 'approved', approvedAt: DateTime(2026, 10, 3), total: 100000, feet: 100),
        AnQuote(id: '2', customerId: 'y', status: 'approved', approvedAt: DateTime(2026, 10, 4), total: 100000, feet: 200),
      ],
      jobMinutes: {'x': 25 * 60},
    );
    expect(a.actualHrsPer100Ft, 25);
    final y = a.jobs.firstWhere((j) => j.customerId == 'y');
    expect(y.laborEstimated, isTrue);
    expect(y.laborHours, 50);
  });

  test('Books: wages and owner money stay out of overhead; ads and materials are their own lines', () {
    final a = Analytics.compute(
      from: from,
      to: to,
      settings: AnSettings.defaults()..facebookPerDay = 0,
      leads: const [],
      quotes: const [],
      txns: [
        AnTxn(date: DateTime(2026, 11, 1), amount: -10000, category: 'Advertising & Promotion', marketing: true),
        AnTxn(date: DateTime(2026, 11, 1), amount: -5000, category: 'Parts & Materials', group: 'cogs'),
        AnTxn(date: DateTime(2026, 11, 1), amount: -7000, category: 'Payroll - Wages'),
        AnTxn(date: DateTime(2026, 11, 1), amount: -2000, category: 'Software'),
        AnTxn(date: DateTime(2026, 11, 1), amount: -2000, category: ''),
        AnTxn(date: DateTime(2026, 11, 1), amount: -9000, category: 'Owner', group: 'equity'),
        AnTxn(date: DateTime(2026, 11, 1), amount: 50000, category: 'Sales', group: 'income'),
      ],
    );
    expect(a.booksAdvertising, 10000);
    expect(a.booksMaterials, 5000);
    expect(a.overhead, 4000);
    expect(a.overheadByCategory, {'Software': 2000, 'Uncategorized': 2000});
  });

  test('ratio labels', () {
    expect(ratioLabel(null), '-');
    expect(ratioLabel(3.44), '3.4:1');
    expect(ratioLabel(12.6), '13:1');
    expect(ltvHealth(0.8), Health.poor);
    expect(ltvHealth(2.1), Health.fair);
  });
}
