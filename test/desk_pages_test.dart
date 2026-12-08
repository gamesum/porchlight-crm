import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/crm.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/jobs.dart';
import 'package:porchlight/crm/pipeline_screen.dart';
import 'package:porchlight/crm/reports_screen.dart';

void main() {
  setUp(() {
    crm.customers
      ..clear()
      ..addAll({
        for (var i = 0; i < 12; i++)
          'c$i': Customer(
            id: 'c$i',
            first: 'Person',
            last: 'Number $i with a long last name',
            city: 'Springfield, IL 62701',
            stage: Stage.values[i % 5],
            tags: ['QuoteIQ', 'Referral'],
            nextStep: i.isEven ? 'Call about the quote and the controller upgrade' : '',
            followUpAt: i.isEven ? DateTime.now().subtract(Duration(days: i)) : null,
          ),
      });
    crm.ready = true;
    jobs.jobs
      ..clear()
      ..addAll({
        for (var i = 0; i < 6; i++)
          'j$i': Job(
            id: 'j$i',
            customerId: 'c$i',
            customerName: 'Person number $i with a long last name',
            address: '1234 South Very Long Street Name Circle, Springfield, IL 62701',
            phone: '(801) 555-0100',
            startAt: DateTime.now().add(Duration(days: i - 2, hours: i)),
            crew: ['a'],
            crewNames: ['Casey Hill', 'Sam Rivera'],
            notes: 'Gate code 1234. Outlet on the north side of the garage behind the trash cans.',
          ),
      });
    jobs.ready = true;
  });


  for (final width in [664.0, 1100.0, 1700.0]) {
    testWidgets('reports at $width px', (t) async {
      t.view.physicalSize = Size(width, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: ReportsScreen())));
      expect(t.takeException(), isNull);
      expect(find.text('New customers'), findsOneWidget);
    });


    testWidgets('pipeline at $width px', (t) async {
      t.view.physicalSize = Size(width, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: PipelineScreen())));
      expect(t.takeException(), isNull);
      expect(find.text('Lead'), findsOneWidget);
    });
  }
}
