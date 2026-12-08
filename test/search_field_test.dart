import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/theme.dart';

void main() {
  testWidgets('the left icon becomes an X with text, and the X clears it', (t) async {
    final seen = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: SearchField(onChanged: seen.add, decoration: const InputDecoration(hintText: 'Search'))),
    ));
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);

    await t.enterText(find.byType(TextField), 'maple');
    await t.pump();
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.byIcon(Icons.search_rounded), findsNothing);

    await t.tap(find.byIcon(Icons.close_rounded));
    await t.pump();
    expect(find.text('maple'), findsNothing);
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
    expect(seen.last, '');
  });

  testWidgets('SearchClearIcon clears a box it does not own', (t) async {
    final c = TextEditingController(text: 'oak');
    var cleared = false;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          SearchClearIcon(controller: c, onChanged: (v) => cleared = v.isEmpty),
          Expanded(child: TextField(controller: c)),
        ]),
      ),
    ));
    await t.tap(find.byIcon(Icons.close_rounded));
    await t.pump();
    expect(c.text, '');
    expect(cleared, isTrue);
  });
}
