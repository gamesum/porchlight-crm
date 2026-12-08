import 'package:flutter_test/flutter_test.dart';
import 'package:porchlight/crm/customer.dart';
import 'package:porchlight/crm/customers_screen.dart';
import 'package:porchlight/nav_tabs.dart';
import 'package:porchlight/team.dart';

List<String> ids(List<Role> rs) => [for (final t in defaultNavTabs(rs)) t.id];

void main() {
  test('only door knockers get the map by default', () {
    expect(ids([Role.setter]), ['home', 'calendar', 'customers', 'chat']);
    // Account is top left of each tab now; Installs off the owner's bar (2026-11-21).
    expect(ids([Role.owner]), ['home', 'calendar', 'customers', 'inbox', 'chat']);
    for (final rs in [
      [Role.owner, Role.setter, Role.bookkeeper],
      [Role.manager, Role.installer, Role.closer],
    ]) {
      final l = ids(rs);
      expect(l.length, lessThanOrEqualTo(maxNavTabs));
      expect(l, contains('calendar'));
      expect(l, isNot(contains('account')));
    }
  });

  test('customers: due follow-ups, then appointments, then pipeline; shelved last', () {
    final now = DateTime(2026, 11, 8, 12);
    Customer c(String id, Stage s, {DateTime? f, DateTime? a, int ago = 0}) => Customer(
        id: id, stage: s, followUpAt: f, nextStep: f == null ? '' : 'Call',
        apptAt: a, updatedAt: now.subtract(Duration(days: ago)));
    final list = byRelevance([
      c('lost', Stage.lost),
      c('old', Stage.lead, ago: 9),
      c('installed', Stage.installed),
      c('new', Stage.quoted, ago: 1),
      c('appt', Stage.appointment, a: now.add(const Duration(days: 2))),
      c('due', Stage.contacted, f: now.subtract(const Duration(days: 1))),
      c('back', Stage.backburner),
      c('later', Stage.lead, f: now.add(const Duration(days: 5)), ago: 3),
    ], now);
    expect([for (final x in list) x.id], ['due', 'appt', 'new', 'later', 'old', 'installed', 'back', 'lost']);
  });
}
