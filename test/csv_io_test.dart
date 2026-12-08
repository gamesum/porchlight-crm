import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/csv_io.dart';
import 'package:porchlight/crm/customer.dart';

const quoteIq = 'Name,First Name,Last Name,Email,Phone,Company,Address,City,State,Zip Code,Property Type,Tags,Created Date\r\n'
    'Alex Morgan,Alex,Morgan,alex.morgan@example.com,(555) 390 8168,,"100 S, Sandy, Utah 84092, United States",Sandy,Utah,84092,Residential,,08/24/2026\r\n'
    'Robin & Jo Fields,Robin & Jo,Fields,R_Fields@example.com,(801) 555 5264,,"12 Example Dr, Sandy, Utah 84092, United States",Sandy,Utah,84092,Residential,"vip; referral",09/08/2026\r\n'
    'Morgan Lee,Morgan,Lee,morgan.lee@example.com,(801) 555 0084,,"79 Example Street, Arvada",Arvada,,,Residential,,08/24/2026\r\n';

void main() {
  test('reads a QuoteIQ export', () {
    final list = customersFromCsv(quoteIq);
    expect(list, hasLength(3));
    final a = list[0];
    expect(a.first, 'Alex');
    expect(a.last, 'Morgan');
    expect(a.phone, '(555) 390-8168');
    expect(a.address, '100 S');
    expect(a.city, 'Sandy, UT 84092');
    final r = list[1];
    expect(r.first, 'Robin & Jo');
    expect(r.email, 'r_fields@example.com');
    expect(r.tags, ['vip', 'referral']);
    expect(list[2].city, 'Arvada');
    expect(list[2].stage, Stage.lead);
  });

  test('round trips through its own export', () {
    final back = customersFromCsv(customersCsv(customersFromCsv(quoteIq)));
    expect(back.map((c) => c.name), ['Alex Morgan', 'Robin & Jo Fields', 'Morgan Lee']);
    expect(back[1].tags, ['vip', 'referral']);
    expect(back[0].city, 'Sandy, UT 84092');
  });

  test('quoted commas, doubled quotes and a BOM', () {
    final rows = parseCsv('﻿a,"b, c","say ""hi"""\nd,e,f');
    expect(rows[0], ['﻿a', 'b, c', 'say "hi"']);
    expect(rows[1], ['d', 'e', 'f']);
  });

  test('duplicates match on email, then phone', () {
    final a = Customer(id: '1', email: 'X@y.com', phone: '1');
    final b = Customer(id: '2', email: 'x@y.com');
    expect(dupeKey(a), dupeKey(b));
    expect(dupeKey(Customer(id: '3', phone: '+1 (801) 555-1212')), dupeKey(Customer(id: '4', phone: '801.555.1212')));
  });
}
