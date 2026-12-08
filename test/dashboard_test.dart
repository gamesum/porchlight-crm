import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/crm.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/jobs.dart';
import 'package:porchlight/screens/dashboard_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('layout round trip drops unknown and repeated tiles', () {
    final s = DashLayout.encode(const [DashItem(DashTile.money, wide: true), DashItem(DashTile.followUps)]);
    final back = DashLayout.decode(s)!;
    expect(back.map((i) => i.tile), [DashTile.money, DashTile.followUps]);
    expect(back.first.wide, isTrue);
    final messy = DashLayout.decode('[{"t":"followUps"},{"t":"nope"},{"t":"followUps","w":true},{"t":"installs"}]')!;
    expect(messy.map((i) => i.tile), [DashTile.followUps, DashTile.installs]);
    expect(DashLayout.decode('not json'), isNull);
    expect(DashLayout.decode(null), isNull);
  });

  test('setters get no price tiles by default', () {
    expect(DashLayout.defaults(seesMoney: false).any((i) => i.tile.pricing), isFalse);
    expect(DashLayout.defaults(seesMoney: true).any((i) => i.tile.pricing), isTrue);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    crm.customers
      ..clear()
      ..addAll({
        for (var i = 0; i < 9; i++)
          'c$i': Customer(
            id: 'c$i',
            first: 'Person',
            last: 'Number $i with a long last name',
            city: 'Springfield, IL 62701',
            stage: Stage.values[i % 6],
            nextStep: 'Call about the controller upgrade and the warranty',
            followUpAt: DateTime.now().subtract(Duration(hours: i * 7)),
          ),
      });
    crm.ready = true;
    jobs.jobs
      ..clear()
      ..addAll({'j1': Job(id: 'j1', customerId: 'c1', customerName: 'Pat', startAt: DateTime.now().add(const Duration(days: 2)))});
    jobs.ready = true;
  });

  for (final width in [390.0, 664.0, 1100.0, 1700.0]) {
    testWidgets('dashboard at $width px, every tile on', (t) async {
      SharedPreferences.setMockInitialValues({
        DashLayout.key(''): DashLayout.encode([for (final x in DashTile.values) DashItem(x, wide: x.index.isEven)]),
      });
      t.view.physicalSize = Size(width, 1400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: DashboardScreen(onGo: (_) {}, onOpenHouse: (_) {}))));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Follow-ups due'), findsOneWidget);
      expect(find.text('Door knocking'), findsOneWidget);
      // Price tiles stay hidden from someone who does not sell.
      expect(find.text('Money'), findsNothing);
    });
  }

  testWidgets('Customize: remove a tile and save', (t) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: DashboardScreen(onGo: (_) {}, onOpenHouse: (_) {}))));
    await t.pumpAndSettle();
    expect(find.text('New customers'), findsOneWidget);
    await t.tap(find.text('Customize'));
    await t.pumpAndSettle();
    final row = find.ancestor(of: find.text('New customers').last, matching: find.byType(ListTile));
    await t.tap(find.descendant(of: row, matching: find.byIcon(Icons.remove_circle_outline_rounded)));
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.text('New customers'), findsNothing);
    final p = await SharedPreferences.getInstance();
    expect(DashLayout.decode(p.getString(DashLayout.key('')))!.any((i) => i.tile == DashTile.newCustomers), isFalse);
  });
}
