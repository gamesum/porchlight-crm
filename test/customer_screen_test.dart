import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/crm.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/customer_screen.dart';
import 'package:porchlight/team.dart';

void main() {
  setUp(() {
    crm.customers
      ..clear()
      ..addAll({
        'c1': Customer(
          id: 'c1',
          first: 'Jordan',
          last: 'Whitaker-Montgomery',
          phone: '(801) 555-0142',
          email: 'jordan@example.com',
          address: '11842 South Very Long Street Name Circle',
          city: 'Springfield, IL 62701',
          stage: Stage.quoted,
          tags: ['HighLevel', 'Referral', 'HOA'],
          nextStep: 'Call about the quote and the controller upgrade',
          followUpAt: DateTime.now().subtract(const Duration(days: 1)),
          apptAt: DateTime.now().add(const Duration(days: 2)),
          notes: 'Gate code 1234. Wants warm white on the front only.',
        ),
        'c2': Customer(id: 'c2', first: 'Sam', stage: Stage.lead),
      });
    crm.ready = true;
    team.me = const Member(uid: 'me', name: 'Sam Rivera', role: Role.owner, active: true);
  });
  tearDown(() => team.me = null);

  for (final id in ['c1', 'c2']) {
    for (final tab in ['Overview', 'Money', 'History', 'Details']) {
      testWidgets('customer $id, $tab tab, on a phone (390 px)', (t) async {
        t.view.physicalSize = const Size(390, 844);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(MaterialApp(home: CustomerScreen(id: id)));
        await t.pump();
        if (tab != 'Overview') {
          await t.tap(find.text(tab));
          await t.pump();
        }
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('New opens everything you can start', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: CustomerScreen(id: 'c1')));
    await t.pump();
    await t.tap(find.text('New'));
    await t.pumpAndSettle();
    expect(find.text('New quote'), findsOneWidget);
    expect(find.text('Reschedule appointment'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
