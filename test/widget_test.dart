import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/models.dart';

void main() {
  test('house round-trips through JSON', () {
    final h = House(id: 'x', lat: 40.6, lng: -111.9, number: '2015', street: 'Example Ave')
      ..knocks.add(Knock(KnockStatus.interested, DateTime(2026, 9, 24), true))
      ..lead = Lead(first: 'Sarah', apptAt: DateTime(2026, 9, 24, 18));
    final back = House.fromJson(h.toJson());
    expect(back.address, '2015 Example Ave');
    expect(back.knocks.single.status, KnockStatus.interested);
    expect(back.lead?.first, 'Sarah');
  });
}
