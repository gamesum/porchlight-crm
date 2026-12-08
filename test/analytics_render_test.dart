import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/analytics_model.dart';
import 'package:porchlight/crm/analytics_screen.dart';

/// Renders the Analytics page with the season spreadsheet's jobs, to look at
/// (flutter test --update-goldens test/analytics_render_test.dart writes
/// test/goldens/analytics_*.png). Skipped unless RENDER_ANALYTICS=1.
void main() {
  Future<void> font(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await l.load();
  }

  Analytics sample() {
    // (customer, feet, price, man-hours, approved)
    final jobs = [
      ('Oliver', 183.0, 375280, 35.75, DateTime(2026, 11, 2)),
      ('Brandon', 205.0, 417520, 47.9, DateTime(2026, 10, 27)),
      ('Vawdrey', 105.0, 225520, 25.0, DateTime(2026, 11, 5)),
      ('Perry', 154.0, 319982, 22.5, DateTime(2026, 11, 10)),
      ('Dale Porter', 70.0, 163864, 14.0, DateTime(2026, 11, 14)),
      ('Kai Palmer', 160.0, 392479, 37.33, DateTime(2026, 11, 16)),
      ('Lynn and Sandy Clark', 256.0, 569197, 52.25, DateTime(2026, 11, 17)),
      ('Ed Dixon', 128.0, 283658, 0.0, DateTime(2026, 11, 18)),
      ('Bob Evans', 137.0, 304210, 0.0, DateTime(2026, 11, 19)),
      ('Lisa', 145.0, 319990, 0.0, DateTime(2026, 11, 22)),
    ];
    final channels = ['meta', 'meta', 'meta', 'web', 'meta', 'referral', 'meta', 'door', 'meta', 'web', 'google', 'meta'];
    final leads = <AnLead>[
      for (final (i, j) in jobs.indexed)
        AnLead(
          id: 'j$i',
          name: j.$1,
          channel: channels[i],
          createdAt: j.$5.subtract(const Duration(days: 6)),
          qualified: channels[i] == 'meta',
          qualifiedAt: j.$5.subtract(const Duration(days: 3)),
          qualifiedAmount: 147,
        ),
      for (var i = 0; i < 48; i++)
        AnLead(
          id: 'x$i',
          channel: channels[i % channels.length],
          createdAt: DateTime(2026, 10, 20).add(Duration(days: i % 36)),
          qualified: i % 4 == 0,
          qualifiedAt: DateTime(2026, 10, 22).add(Duration(days: i % 34)),
          qualifiedAmount: i % 8 == 0 ? 25 : 147,
        ),
    ];
    final quotes = <AnQuote>[
      for (final (i, j) in jobs.indexed)
        AnQuote(id: 'q$i', customerId: 'j$i', status: 'approved', sentAt: j.$5, approvedAt: j.$5, total: j.$3, feet: j.$2),
      for (var i = 0; i < 9; i++)
        AnQuote(
            id: 'd$i',
            customerId: 'x$i',
            status: i < 6 ? 'declined' : 'sent',
            sentAt: DateTime(2026, 11, 3 + i),
            decidedAt: DateTime(2026, 11, 6 + i),
            total: 300000),
    ];
    return Analytics.compute(
      from: DateTime(2026, 9, 1),
      to: DateTime(2026, 11, 27),
      leads: leads,
      quotes: quotes,
      jobMinutes: {
        for (final (i, j) in jobs.indexed)
          if (j.$4 > 0) 'j$i': (j.$4 * 60).round()
      },
      txns: [
        AnTxn(date: DateTime(2026, 11, 15), amount: -89826, category: 'Advertising & Promotion', marketing: true),
        AnTxn(date: DateTime(2026, 11, 20), amount: -283000, category: 'Parts & Materials', group: 'cogs'),
        AnTxn(date: DateTime(2026, 11, 19), amount: -100000, category: 'Professional Fees'),
        AnTxn(date: DateTime(2026, 11, 19), amount: -35000, category: 'Tools & Equipment'),
        AnTxn(date: DateTime(2026, 11, 11), amount: -15899, category: 'Vehicle - Repairs'),
        AnTxn(date: DateTime(2026, 11, 13), amount: -17909, category: 'Insurance'),
        AnTxn(date: DateTime(2026, 11, 4), amount: -13157, category: 'Software'),
        AnTxn(date: DateTime(2026, 11, 11), amount: -9085, category: 'Vehicle - Fuel'),
      ],
      payments: [AnPayment(DateTime(2026, 11, 19), 1500000)],
      outstanding: 812000,
      settings: AnSettings.defaults()..referralsPerCustomer = 0.25,
    );
  }

  for (final (name, w, h) in [('desktop', 1440.0, 3300.0), ('phone', 412.0, 5200.0)]) {
    testWidgets('analytics page renders ($name)', (tester) async {
      await font('Roboto', [
        'C:/src/flutter/bin/cache/artifacts/material_fonts/roboto-regular.ttf',
        'C:/src/flutter/bin/cache/artifacts/material_fonts/roboto-medium.ttf',
        'C:/src/flutter/bin/cache/artifacts/material_fonts/roboto-bold.ttf',
        'C:/src/flutter/bin/cache/artifacts/material_fonts/roboto-black.ttf',
      ]);
      await font('MaterialIcons', ['C:/src/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf']);
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: Scaffold(body: AnalyticsScreen(preview: sample())),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/analytics_$name.png'));
    }, skip: Platform.environment['RENDER_ANALYTICS'] != '1');
  }
}
