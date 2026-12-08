import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/desk.dart';

void main() {
  for (final width in [664.0, 1200.0, 1700.0]) {
    testWidgets('header and table lay out at $width px without overflow', (t) async {
      t.view.physicalSize = Size(width, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final tapped = <int>[];
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            DeskHeader(
              title: 'Customers',
              subtitle: '40 total',
              search: DeskSearch(controller: TextEditingController(), hint: 'Search', onChanged: (_) {}),
              actions: [
                for (final l in ['All stages', 'Tags', 'Doors', 'Export CSV', 'Import CSV'])
                  DeskButton(l, Icons.add, onPressed: () {}),
                DeskButton('Create Customer', Icons.add, primary: true, onPressed: () {}),
              ],
            ),
            Expanded(
              child: DeskTable<int>(
                rows: List.generate(40, (i) => i),
                onTap: tapped.add,
                initialSort: 0,
                cols: [
                  DeskCol('Name', flex: 3, sortBy: (i) => i, (i) => cellText('Person number $i with a long name', bold: true)),
                  DeskCol('Stage', (i) => const StatusPill('Appointment', Colors.blue)),
                  DeskCol('Email', flex: 3, (i) => cellText('someone.$i@example.com')),
                ],
              ),
            ),
          ]),
        ),
      ));
      expect(t.takeException(), isNull);
      expect(find.text('1-25 of 40'), findsOneWidget);

      // Sort descending, then page forward.
      await t.tap(find.text('Name'));
      await t.pump();
      expect(find.text('Person number 39 with a long name'), findsOneWidget);
      await t.tap(find.byIcon(Icons.chevron_right_rounded));
      await t.pump();
      expect(find.text('26-40 of 40'), findsOneWidget);
      await t.tap(find.text('Person number 14 with a long name'));
      expect(tapped, [14]);
    });
  }
}
