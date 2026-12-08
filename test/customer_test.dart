import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/models.dart';

House _door({String type = 'lead', DateTime? appt}) => House(
      id: 'h1',
      lat: 40.7,
      lng: -111.9,
      number: '12',
      street: 'Main St',
      city: 'Sandy',
      lead: Lead(type: type, first: 'Pat', last: 'Lee', phone: '801-555-0101', apptAt: appt),
    );

void main() {
  test('a converted door becomes a customer with the door id', () {
    final c = Customer.fromHouse(_door(appt: DateTime(2030)), ownerId: 'u1', ownerName: 'Sam');
    expect(c.id, 'h1');
    expect(c.houseId, 'h1');
    expect(c.name, 'Pat Lee');
    expect(c.fullAddress, '12 Main St, Sandy');
    expect(c.stage, Stage.appointment);
    expect(c.ownerId, 'u1');
  });

  test('re-syncing a door never drags a later stage backwards', () {
    final c = Customer.fromHouse(_door())..stage = Stage.quoted;
    Customer.fromHouse(_door(appt: DateTime(2030)), into: c);
    expect(c.stage, Stage.quoted);
    Customer.fromHouse(_door(type: 'customer'), into: c);
    expect(c.stage, Stage.sold);
    c.stage = Stage.lost;
    Customer.fromHouse(_door(type: 'customer'), into: c);
    expect(c.stage, Stage.lost);
  });

  test('json round trip keeps tags and opt-outs', () {
    final c = Customer(id: 'x', first: 'A', tags: ['HOA'], emailOk: false, stage: Stage.sold);
    final back = Customer.fromJson(c.toJson());
    expect(back.tags, ['HOA']);
    expect(back.emailOk, isFalse);
    expect(back.smsOk, isTrue);
    expect(back.stage, Stage.sold);
  });

  test('city, state and zip split apart and back', () {
    expect(Customer.splitCity('Sandy, UT 84070'), ('Sandy', 'UT', '84070'));
    expect(Customer.splitCity('Salt Lake City'), ('Salt Lake City', '', ''));
    expect(Customer.splitCity('Springfield ut'), ('Springfield', 'UT', ''));
    expect(Customer.splitCity('84043'), ('', '', '84043'));
    expect(Customer.splitCity('Draper, UT 84020-1234'), ('Draper', 'UT', '84020-1234'));
    expect(Customer.splitCity(''), ('', '', ''));
    expect(Customer.joinCity('Sandy', 'ut', '84070'), 'Sandy, UT 84070');
    expect(Customer.joinCity('Sandy', '', ''), 'Sandy');
    expect(Customer.joinCity('', 'UT', '84070'), 'UT 84070');
  });
}
