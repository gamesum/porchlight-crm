import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/quote.dart';

Quote listQuote({int depositAmount = 0}) => Quote(
      id: 'q',
      customerId: 'c',
      mode: 'list',
      taxPct: 10,
      depositPct: 50,
      depositAmount: depositAmount,
      options: [
        QuoteOption(name: 'Front', discount: 1000, lines: [QuoteLine(qty: 100, rate: 2500)]),
        QuoteOption(name: 'Garage', lines: [QuoteLine(qty: 40, rate: 2500)]),
        QuoteOption(name: 'Back', lines: [QuoteLine(qty: 60, rate: 2500)]),
      ],
    );

void main() {
  test('kept options become one purchase (same as boughtOption on the server)', () {
    final q = listQuote()..kept = [2, 0];
    final o = q.chosenOption!;
    expect(o.name, 'Front + Back');
    // 2500 - 10 + 1500 = 3990, plus 10% tax.
    expect(q.total(o), 438900);
    expect(q.deposit(o), 219450);
  });

  test('nothing kept yet: no chosen option; range runs to all of them', () {
    final q = listQuote();
    expect(q.chosenOption, isNull);
    expect(q.range.$1, q.total(q.options[1]));
    expect(q.range.$2, q.total(q.combined([0, 1, 2])));
  });

  test('a flat deposit beats the percent, never more than the total', () {
    final q = listQuote(depositAmount: 50000)..kept = [1];
    expect(q.deposit(q.chosenOption!), 50000);
    expect(q.depositLabel, 'Deposit');
    final big = listQuote(depositAmount: 99999999)..kept = [1];
    expect(big.deposit(big.chosenOption!), big.total(big.chosenOption!));
  });

  test('older pick-one quotes work as before', () {
    final q = Quote.fromJson({...listQuote().toJson(), 'mode': null, 'chosen': 1});
    expect(q.isList, isFalse);
    expect(q.chosenOption!.name, 'Garage');
  });
}
