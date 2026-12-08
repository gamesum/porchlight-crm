import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';

Quote _quote() => Quote(
      id: 'q1',
      customerId: 'c1',
      customerName: 'Pat',
      taxPct: 7.25,
      depositPct: 50,
      options: [
        QuoteOption(name: 'Front', lines: [QuoteLine(name: 'Lights', unit: 'ft', qty: 100, rate: 2500)]),
        QuoteOption(name: 'Whole house', discount: 10000, lines: [
          QuoteLine(name: 'Lights', unit: 'ft', qty: 220, rate: 2500),
          QuoteLine(name: 'Controller', unit: 'each', qty: 1, rate: 35000),
        ]),
      ],
    );

void main() {
  test('option totals: discount, then tax, then deposit', () {
    final q = _quote();
    final o = q.options[1];
    expect(o.subtotal, 585000);
    expect(q.discounted(o), 575000);
    expect(q.tax(o), 41688); // 7.25% of 5,750.00, rounded to the cent
    expect(q.total(o), 616688);
    expect(q.deposit(o), 308344);
    expect(q.rangeLabel, '\$2,681.25 – \$6,166.88');
  });

  test('deposit and balance invoices add back up to the quote', () {
    final q = _quote()..chosen = 1;
    final dep = Invoice.fromQuote(q, deposit: true);
    final bal = Invoice.fromQuote(q, deposit: false);
    expect(dep.total + bal.total, q.total(q.options[1]));
    expect(Invoice.itemized(q).total, q.total(q.options[1]));
  });

  test('payments bring the balance to zero, never below', () {
    final i = Invoice(id: 'i', customerId: 'c', lines: [QuoteLine(name: 'x', unit: 'flat', rate: 10000)]);
    i.payments.add(Payment(amount: 4000, method: 'cash', at: DateTime(2030)));
    expect(i.balance, 6000);
    i.payments.add(Payment(amount: 9000, method: 'card', at: DateTime(2030)));
    expect(i.balance, 0);
  });

  test('money parsing', () {
    expect(parseMoney('\$1,234.50'), 123450);
    expect(parseMoney('25'), 2500);
    expect(parseMoney('abc'), isNull);
  });

  test('quote json round trip', () {
    final q = _quote()..chosen = 1;
    final back = Quote.fromJson(q.toJson());
    expect(back.options.length, 2);
    expect(back.options[1].discount, 10000);
    expect(back.token, q.token);
    expect(back.total(back.options[1]), q.total(q.options[1]));
  });

  test('a template carries options, add-ons and photos', () {
    final q = _quote()..options.first.photos.add('https://x/p.jpg');
    q.addons.add(QuoteLine(name: 'Extra controller', unit: 'each', rate: 15000));
    final t = QuoteTemplate.fromJson(QuoteTemplate.of(q, 'Package').toJson());
    expect(t.options.length, 2);
    expect(t.options.first.photos, ['https://x/p.jpg']);
    expect(t.addons.single.name, 'Extra controller');
    final fresh = Quote(id: '', customerId: 'c2')..picked = [0];
    t.applyTo(fresh);
    expect(fresh.options[1].lines.length, 2);
    expect(fresh.options.first.photos, ['https://x/p.jpg']);
    expect(fresh.picked, isEmpty);
    // Removing a photo from the new quote leaves the template and the source alone.
    fresh.options.first.photos.clear();
    expect(t.options.first.photos, isNotEmpty);
    expect(q.options.first.photos, isNotEmpty);
  });
}
