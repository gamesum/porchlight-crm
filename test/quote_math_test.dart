import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/invoice.dart';
import 'package:porchlight/crm/quote.dart';

// Must agree with the add-on case in functions/smoke-quote.mjs.
Quote _q() => Quote(
      id: 'q2',
      customerId: 'c1',
      taxPct: 10,
      depositPct: 50,
      options: [
        QuoteOption(name: 'Front', discount: 5000, lines: [QuoteLine(name: 'Lights', unit: 'ft', qty: 100, rate: 2700)]),
      ],
      addons: [
        QuoteLine(name: 'Tree', unit: 'each', qty: 1, rate: 30000),
        QuoteLine(name: 'Warranty', unit: 'flat', qty: 1, rate: 20000),
      ],
    );

void main() {
  test('no add-ons until picked', () {
    final q = _q();
    expect(q.total(q.options[0]), 291500);
  });

  test('picked add-ons skip the discount and are taxed', () {
    final q = _q()..picked = [1];
    expect(q.total(q.options[0]), 313500);
    expect(q.deposit(q.options[0]), 156750);
  });

  test('a repeated or unknown index counts once / not at all', () {
    final q = _q()..picked = [1, 1, 7];
    expect(q.extras, 20000);
  });

  test('add-ons survive the JSON round trip', () {
    final q = _q()..picked = [0];
    final back = Quote.fromJson(q.toJson());
    expect(back.addons.map((l) => l.name), ['Tree', 'Warranty']);
    expect(back.picked, [0]);
  });

  test('itemized invoice carries the picked add-ons', () {
    final q = _q()
      ..chosen = 0
      ..picked = [0];
    final i = Invoice.itemized(q);
    expect(i.lines.map((l) => l.name), ['Lights', 'Tree']);
    expect(i.total, q.total(q.options[0]));
  });

  group('discount on the whole quote', () {
    // Must agree with the quote-discount case in functions/smoke-quote.mjs.
    Quote list() => Quote(id: 'q3', customerId: 'c1', mode: 'list', depositPct: 0, options: [
          QuoteOption(name: 'Front', lines: [QuoteLine(unit: 'flat', qty: 1, rate: 100000)]),
          QuoteOption(name: 'Back', discount: 10000, lines: [QuoteLine(unit: 'flat', qty: 1, rate: 50000)]),
        ]);

    test('percent comes off every option after its own discount', () {
      final q = list()..discountPct = 10;
      expect(q.total(q.options[0]), 90000);
      expect(q.total(q.options[1]), 36000);
      expect(q.total(q.combined([0, 1])), 126000);
    });

    test('a flat amount comes off the kept options together, not each card', () {
      final q = list()..discountAmount = 5000;
      expect(q.total(q.options[0]), 100000);
      expect(q.total(q.combined([0])), 95000);
      expect(q.total(q.combined([0, 1])), 135000);
    });

    test('percent and flat together, as functions/smoke-quote.mjs', () {
      final q = list()
        ..discountPct = 10
        ..discountAmount = 5000
        ..depositPct = 50;
      expect(q.total(q.combined([0, 1])), 121000);
      expect(q.deposit(q.combined([0, 1])), 60500);
    });

    test('on a pick-one quote the flat amount comes off each option', () {
      final q = list()
        ..mode = 'pick'
        ..discountAmount = 5000;
      expect(q.total(q.options[0]), 95000);
      expect(q.total(q.options[1]), 35000);
    });

    test('never below zero', () {
      final q = list()..discountAmount = 999999999;
      expect(q.total(q.combined([0, 1])), 0);
    });

    test('itemized invoice matches the quote total', () {
      final q = list()
        ..discountPct = 5
        ..discountAmount = 2000
        ..kept = [0, 1]
        ..taxPct = 7.25;
      final i = Invoice.itemized(q);
      expect(i.total, q.total(q.chosenOption!));
    });

    test('survives the JSON round trip', () {
      final q = list()
        ..discountPct = 12.5
        ..discountAmount = 300
        ..discountLabel = 'Fall promo';
      final back = Quote.fromJson(q.toJson());
      expect([back.discountPct, back.discountAmount, back.discountLabel], [12.5, 300, 'Fall promo']);
    });
  });

  group('price list order', () {
    test('dragged order first, then the rest by name', () {
      final l = [
        PriceItem(id: 'a', name: 'Zip ties'),
        PriceItem(id: 'b', name: 'Controller', order: 1),
        PriceItem(id: 'c', name: 'Lights', order: 0),
        PriceItem(id: 'd', name: 'apron'),
      ]..sort(PriceItem.compare);
      expect(l.map((p) => p.id), ['c', 'b', 'd', 'a']);
    });

    test('order survives a save', () {
      expect(PriceItem.fromJson(PriceItem(id: 'a', name: 'X', order: 3).toJson()).order, 3);
      expect(PriceItem(id: 'a', name: 'X').toJson().containsKey('order'), false);
    });
  });

  test('Set total: a deal price lands exactly, the percent off stays', () {
    final o = QuoteOption(lines: [QuoteLine(name: 'Lights', unit: 'ft', qty: 1, rate: 377750)]);
    final q = Quote(id: 'q', customerId: 'c', discountPct: 20, options: [o]);
    expect(q.total(o), 302200);
    o.discount = q.discountForTotal(o, 300000)!;
    expect(q.total(o), 300000);
    expect(q.discountPct, 20);
    // Above the price before the option's own discount, or below zero: no.
    expect(q.discountForTotal(o, 302201), isNull);
    expect(q.discountForTotal(o, -1), isNull);
  });

  test('Set total with tax: the nearest at or under the price', () {
    final q = _q();
    final o = q.options[0];
    final d = q.discountForTotal(o, 250000)!;
    o.discount = d;
    expect(q.total(o), lessThanOrEqualTo(250000));
    expect(q.total(o), greaterThan(249990));
  });

  test('parts of one area: group survives a save, part names drop the area', () {
    final o = QuoteOption(name: 'Front upper', group: 'Front');
    final back = QuoteOption.fromJson(o.toJson());
    expect(back.group, 'Front');
    expect(back.partName, 'Upper');
    expect(QuoteOption(name: 'Garage', group: 'Front').partName, 'Garage');
    expect(QuoteOption(name: 'Front').toJson().containsKey('group'), false);
  });

  test('Set total for the whole quote: options together land on the price, split by size', () {
    final a = QuoteOption(name: 'Front', lines: [QuoteLine(name: 'L', unit: 'ft', qty: 1, rate: 200000)]);
    final b = QuoteOption(name: 'Back', lines: [QuoteLine(name: 'L', unit: 'ft', qty: 1, rate: 100000)]);
    final q = Quote(id: 'q', customerId: 'c', mode: 'list', discountPct: 20, taxPct: 7.25, options: [a, b]);
    final ds = q.discountsForTotal(240000)!;
    a.discount = ds[0];
    b.discount = ds[1];
    final all = q.combined([0, 1]);
    expect(q.total(all), lessThanOrEqualTo(240000));
    expect(q.total(all), greaterThan(239990));
    expect(ds[0], closeTo(ds[1] * 2, 2), reason: 'the bigger option carries twice the share');
    expect(q.discountPct, 20);
    expect(q.discountsForTotal(999999999), isNull);
  });
}
