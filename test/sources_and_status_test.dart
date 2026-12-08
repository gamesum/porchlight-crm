import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';
import 'package:porchlight/screens/dash_insights.dart';

void main() {
  test('old website leads sort into the ad they came from', () {
    expect(adChannel('web', 'Form: landing page', []), 'meta');
    expect(adChannel('web', 'Form: contact form\nAd: facebook / Fall promo', []), 'meta');
    expect(adChannel('web', 'Form: contact form\nAd: ig', []), 'meta');
    expect(adChannel('web', 'Form: website\nAd: google / search', []), 'google');
    expect(adChannel('web', 'Form: Facebook Lead Form', ['HighLevel']), 'meta');
    expect(adChannel('web', 'Form: contact form', []), 'web');
    expect(adChannel('web', 'Form: contact form\nAd: bigfoot', []), 'web');
    expect(adChannel('door', 'Form: landing page', ['HighLevel']), 'door');
    expect(onlineSource('meta') && onlineSource('google') && onlineSource('web'), isTrue);
    expect(onlineSource('door'), isFalse);
  });

  test('sales status splits paid, serviced-owed and not installed', () {
    final now = DateTime.now();
    QuoteOption opt(int cents) => QuoteOption(name: 'A', lines: [QuoteLine(name: 'x', unit: 'flat', qty: 1, rate: cents)]);
    Quote won(String id, String c, int v) => Quote(id: id, customerId: c, ownerId: 'b', ownerName: 'S',
        status: QuoteStatus.approved, options: [opt(v)], chosen: 0, sentAt: now, approvedAt: now);
    final x = Insights(
      now: now,
      customers: [
        Customer(id: 'c1', stage: Stage.installed),
        Customer(id: 'c2', stage: Stage.installed),
        Customer(id: 'c3', stage: Stage.sold),
      ],
      quotes: [won('q1', 'c1', 100000), won('q2', 'c2', 200000), won('q3', 'c3', 300000)],
      invoices: [
        Invoice(id: 'i1', customerId: 'c1', quoteId: 'q1', payments: [Payment(amount: 100000, method: 'card', at: now)]),
        Invoice(id: 'i2', customerId: 'c2', quoteId: 'q2', payments: [Payment(amount: 50000, method: 'card', at: now)]),
        Invoice(id: 'i3', customerId: 'c3', payments: [Payment(amount: 60000, method: 'cash', at: now)]),
        Invoice(id: 'i4', customerId: 'c3', quoteId: 'q3', status: InvoiceStatus.void_,
            payments: [Payment(amount: 99999, method: 'cash', at: now)]),
      ],
    );
    final s = x.salesStatus(x.yearStart);
    expect(s.paid, 210000);
    expect(s.servicedOwed, 150000);
    expect(s.notServiced, 240000);
  });
}
