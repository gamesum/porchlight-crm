import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/customer.dart';

void main() {
  final now = DateTime(2026, 11, 5);
  Customer c(Stage s, {DateTime? stageAt, DateTime? updatedAt}) =>
      Customer(id: 'c', stage: s, stageAt: stageAt, updatedAt: updatedAt ?? now);

  test('sold or installed over 2 months ago is archived', () {
    expect(c(Stage.sold, stageAt: DateTime(2026, 8, 20)).archived(now), isTrue);
    expect(c(Stage.installed, stageAt: DateTime(2026, 8, 1)).archived(now), isTrue);
  });
  test('recent sales stay on the board', () {
    expect(c(Stage.sold, stageAt: DateTime(2026, 10, 1)).archived(now), isFalse);
  });
  test('other stages never archive', () {
    expect(c(Stage.quoted, stageAt: DateTime(2025, 1, 1)).archived(now), isFalse);
    expect(c(Stage.lost, stageAt: DateTime(2025, 1, 1)).archived(now), isFalse);
  });
  test('no stage date falls back to the last update', () {
    expect(c(Stage.sold, updatedAt: DateTime(2026, 7, 1)).archived(now), isTrue);
    expect(c(Stage.sold, updatedAt: DateTime(2026, 10, 30)).archived(now), isFalse);
  });
  test('stageAt round-trips through JSON', () {
    final j = c(Stage.sold, stageAt: DateTime(2026, 9, 1)).toJson();
    expect(Customer.fromJson({...j, 'stageAt': DateTime(2026, 9, 1).millisecondsSinceEpoch}).stageAt, DateTime(2026, 9, 1));
  });
}
