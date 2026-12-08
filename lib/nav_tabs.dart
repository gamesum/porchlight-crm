import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth.dart';
import 'main.dart' show Tabs;
import 'team.dart';
import 'theme.dart';

/// One tab the phone's bottom bar can hold.
class NavTab {
  final String id;
  final int tab;
  final IconData icon;
  final String label;
  /// Whether someone with these roles may have this tab.
  final bool Function(List<Role>) can;
  const NavTab(this.id, this.tab, this.icon, this.label, this.can);
}

bool _front(List<Role> rs) => !(rs.isNotEmpty && rs.every((r) => r.backOffice));
bool _always(List<Role> _) => true;
bool _installs(List<Role> rs) => rs.any((r) => r == Role.installer || r.manages);
bool _sells(List<Role> rs) => rs.any((r) => r.runsCrm || r == Role.closer);
bool _books(List<Role> rs) => rs.any((r) => r.keepsBooks);
bool _hours(List<Role> rs) => rs.any((r) => r.seesTimesheets);
bool _manages(List<Role> rs) => rs.any((r) => r.manages);

/// Every tab, in the order a role's defaults are laid out.
const List<NavTab> navCatalog = [
  NavTab('home', Tabs.home, Icons.home_outlined, 'Home', _always),
  NavTab('calendar', Tabs.calendar, Icons.calendar_month_outlined, 'Calendar', _always),
  NavTab('customers', Tabs.leads, Icons.people_alt_outlined, 'Customers', _front),
  NavTab('inbox', Tabs.inbox, Icons.forum_outlined, 'Inbox', _sells),
  NavTab('chat', Tabs.chat, Icons.question_answer_outlined, 'Chat', _always),
  NavTab('analytics', Tabs.analytics, Icons.query_stats_rounded, 'Analytics', _manages),
  NavTab('account', Tabs.account, Icons.account_circle_outlined, 'Account', _always),
];

/// More than this and the labels stop fitting on a phone.
const maxNavTabs = 8;

/// What each role starts with. Only door knockers get the map; a person
/// with several roles gets them all, in catalog order.
Set<String> _defaultsFor(Role r) => switch (r) {
      Role.setter => {'home', 'map', 'calendar', 'customers', 'chat'},
      Role.closer => {'home', 'calendar', 'customers', 'inbox', 'chat'},
      Role.marketing => {'home', 'calendar', 'customers', 'inbox', 'chat'},
      Role.manager || Role.owner => {'home', 'calendar', 'customers', 'inbox', 'chat', 'inventory'},
      Role.installer => {'home', 'calendar', 'installs', 'inventory', 'chat'},
      Role.bookkeeper => {'home', 'calendar', 'chat', 'books', 'timesheets'},
    };

List<Role> get _myRoles => team.me?.roles ?? const <Role>[];

/// The bar someone with [roles] starts with (also drawn in the role preview).
List<NavTab> defaultNavTabs([List<Role>? roles]) {
  final rs = roles ?? _myRoles;
  // Everyone gets the calendar: the whole company's schedule is on it.
  // Account is top left of each tab now, not on the bar.
  final want = <String>{'calendar'};
  for (final r in rs) {
    want.addAll(_defaultsFor(r));
  }
  var list = [for (final t in navCatalog) if (want.contains(t.id) && t.can(rs)) t];
  // Several roles can add up to too many: keep Calendar and the first ones.
  if (list.length > maxNavTabs) {
    final cal = list.firstWhere((t) => t.id == 'calendar');
    final rest = list.where((t) => t.id != 'calendar').take(maxNavTabs - 1).toList();
    list = [for (final t in navCatalog) if (t == cal || rest.contains(t)) t];
  }
  return list;
}

/// A manager's own bottom bar, kept on this device.
class NavPrefs extends ChangeNotifier {
  NavPrefs._();
  static final instance = NavPrefs._();

  String? _uid;
  List<String>? _custom;

  /// Only managers pick their own tabs; everyone else gets their role's.
  bool get canCustomize => team.isManager;

  String get _key => 'navTabs.${_uid ?? ''}';

  Future<void> load() async {
    final uid = Auth.instance.user?.uid;
    if (uid == _uid) return;
    _uid = uid;
    final p = await SharedPreferences.getInstance();
    _custom = p.getStringList(_key);
    // Bars saved before Installs and Stock were defaults get them once.
    final c = _custom;
    if (c != null && !(p.getBool('$_key.v2') ?? false)) {
      for (final id in const ['installs', 'inventory']) {
        if (c.contains(id) || c.length >= maxNavTabs) continue;
        final at = c.indexOf('account');
        c.insert(at < 0 ? c.length : at, id);
      }
      await p.setStringList(_key, c);
      await p.setBool('$_key.v2', true);
    }
    // 2026-11-21: Account moved top left; Installs off the bar unless they install.
    if (c != null && !(p.getBool('$_key.v3') ?? false)) {
      c.remove('account');
      if (!_myRoles.contains(Role.installer)) c.remove('installs');
      await p.setStringList(_key, c);
      await p.setBool('$_key.v3', true);
    }
    notifyListeners();
  }

  /// The bar to show: the manager's pick (minus anything their role lost),
  /// or the role's defaults.
  List<NavTab> get tabs {
    load();
    final c = _custom;
    if (!canCustomize || c == null) return defaultNavTabs();
    final byId = {for (final t in navCatalog) t.id: t};
    final list = [for (final id in c) if (byId[id]?.can(_myRoles) ?? false) byId[id]!];
    if (!list.any((t) => t.id == 'calendar')) list.insert(list.isEmpty ? 0 : 1, byId['calendar']!);
    return list;
  }

  Future<void> save(List<String>? ids) async {
    _custom = ids;
    final p = await SharedPreferences.getInstance();
    if (ids == null) {
      await p.remove(_key);
    } else {
      await p.setStringList(_key, ids);
    }
    notifyListeners();
  }
}

final navPrefs = NavPrefs.instance;

/// Add, remove and reorder the bottom tabs (managers).
Future<void> showNavCustomize(BuildContext context) async {
  final shown = [...navPrefs.tabs];
  final r = await showDialog<Object>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      final hidden = [for (final t in navCatalog) if (t.can(_myRoles) && !shown.contains(t)) t];
      final full = shown.length >= maxNavTabs;
      return AlertDialog(
        title: const Text('Bottom tabs'),
        content: SizedBox(
          width: 420,
          height: 440,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Drag to reorder. Up to $maxNavTabs tabs; Calendar always stays. '
                'Account is top left of each tab; everything else is under it.',
                style: TextStyle(color: C.ink2, fontSize: 13)),
            const SizedBox(height: 8),
            Expanded(
              child: ReorderableListView(
                buildDefaultDragHandles: false,
                onReorderItem: (a, b) => setD(() => shown.insert(b, shown.removeAt(a))),
                footer: hidden.isEmpty
                    ? null
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 4),
                          child: Text(full ? 'More tabs (remove one to add another)' : 'More tabs',
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        for (final h in hidden)
                          ListTile(
                            dense: true,
                            leading: Icon(h.icon, color: C.muted),
                            title: Text(h.label),
                            trailing: IconButton(
                              tooltip: 'Add',
                              icon: Icon(Icons.add_circle_outline_rounded, color: full ? C.muted : C.blue),
                              onPressed: full ? null : () => setD(() {
                                shown.add(h);
                              }),
                            ),
                          ),
                      ]),
                children: [
                  for (var n = 0; n < shown.length; n++)
                    ListTile(
                      key: ValueKey(shown[n].id),
                      dense: true,
                      leading: ReorderableDragStartListener(
                        index: n,
                        child: const Icon(Icons.drag_indicator_rounded),
                      ),
                      title: Row(children: [
                        Icon(shown[n].icon, size: 20, color: C.ink2),
                        const SizedBox(width: 10),
                        Text(shown[n].label),
                      ]),
                      trailing: shown[n].id == 'calendar'
                          ? null
                          : IconButton(
                              tooltip: 'Remove',
                              icon: const Icon(Icons.remove_circle_outline_rounded, color: C.red),
                              onPressed: shown.length <= 2 ? null : () => setD(() => shown.removeAt(n)),
                            ),
                    ),
                ],
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'reset'), child: const Text('Reset to default')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, shown), child: const Text('Save')),
        ],
      );
    }),
  );
  if (r == 'reset') await navPrefs.save(null);
  if (r is List<NavTab>) await navPrefs.save([for (final t in r) t.id]);
}
