import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models.dart';
import '../screens/contacts_screen.dart';
import '../theme.dart';
import '../utils.dart';
import 'crm.dart';
import 'csv_io.dart';
import 'customer.dart';
import 'customer_screen.dart';
import 'desk.dart';

/// The Customers tab: every person we sell to, by stage. "Doors" keeps the
/// old Leads list (call backs and conversations that have no name yet).
class CustomersTab extends StatefulWidget {
  final void Function(House) onOpenHouse;
  const CustomersTab({super.key, required this.onOpenHouse});
  @override
  State<CustomersTab> createState() => _CustomersTabState();
}

class _CustomersTabState extends State<CustomersTab> {
  int view = 0; // 0 customers, 1 doors
  Stage? stage;

  /// The Archived filter: only customers archived by hand.
  bool archivedOnly = false;
  String q = '';
  final searchC = TextEditingController();

  @override
  void dispose() {
    searchC.dispose();
    super.dispose();
  }

  bool _matches(Customer c) {
    if (archivedOnly) return c.isArchived && (q.isEmpty || _hit(c));
    // Archived customers stay out until the Archived filter is picked; a
    // search still finds them.
    if (c.isArchived && q.isEmpty) return false;
    if (stage != null && c.stage != stage) return false;
    // Lost and Backburner stay out of the list until their chip is picked
    // (a search still finds them, at the bottom).
    if (stage == null && q.isEmpty && c.stage.shelved) return false;
    if (q.isEmpty) return true;
    return _hit(c);
  }

  bool _hit(Customer c) => [c.name, c.phone, c.email, c.fullAddress, c.notes, ...c.tags]
      .join(' ')
      .toLowerCase()
      .contains(q.toLowerCase());

  void _open(Customer c) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse),
      ));

  Future<void> _add() async {
    final c = await Navigator.of(context).push(MaterialPageRoute<Customer>(
      builder: (_) => CustomerEditScreen(customer: Customer(id: '', source: 'other')),
    ));
    if (c != null && mounted) _open(c);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: crm,
        builder: (context, _) {
          final all = crm.all;
          final list = byRelevance(all.where(_matches));
          final active = all.where((c) => !c.stage.shelved && !c.isArchived).length;
          if (isDesk(context)) return _desk(all, list, active);
          return Column(children: [
            TabHeader(
              'Customers',
              subtitle: view == 0 ? '$active active customer${active == 1 ? '' : 's'}' : 'Door follow-ups',
              actions: [
                if (view == 0)
                  IconButton(
                    onPressed: _add,
                    tooltip: 'Add a customer',
                    icon: const Icon(Icons.person_add_alt_rounded, color: Color(0xFF3D4B5F)),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Seg(options: const ['Customers', 'Doors'], selected: view, onTap: (i) => setState(() => view = i)),
            ),
            if (view == 1)
              Expanded(child: ContactsScreen(onOpen: widget.onOpenHouse, embedded: true))
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(999)),
                  child: Row(children: [
                    SearchClearIcon(
                        controller: searchC, onChanged: (v) => setState(() => q = v.trim()), color: const Color(0xFF3D4B5F)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: searchC,
                        onChanged: (v) => setState(() => q = v.trim()),
                        style: const TextStyle(fontSize: 16),
                        decoration: bare('Search name, phone, address, tag'),
                      ),
                    ),
                  ]),
                ),
              ),
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  children: [
                    _chip('Active', null, active),
                    for (final s in Stage.values) _chip(s.label, s, all.where((c) => c.stage == s && !c.isArchived).length),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: PillChip(
                          'Archived  ${all.where((c) => c.isArchived).length}',
                          on: archivedOnly,
                          onTap: () => setState(() {
                                archivedOnly = true;
                                stage = null;
                              })),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: C.line),
              Expanded(
                child: !crm.ready
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                    : list.isEmpty
                        ? ListView(children: [
                            EmptyState(crm.error ??
                                (all.isEmpty
                                    ? 'No customers yet.\nConvert a door to a lead, or tap + to add one.'
                                    : 'Nobody matches.')),
                          ])
                        : ListView.separated(
                            itemCount: list.length,
                            separatorBuilder: (_, __) => const Divider(height: 1, indent: 66, color: C.line),
                            itemBuilder: (_, i) => _row(list[i]),
                          ),
              ),
            ],
          ]);
        },
      );

  // ---------- desktop ----------

  Future<void> _import() async {
    final m = ScaffoldMessenger.of(context);
    try {
      final r = await importCustomers();
      if (r == null) return;
      final (added, skipped) = r;
      snack(m, 'Imported $added customer${added == 1 ? '' : 's'}'
          '${skipped > 0 ? ', skipped $skipped already here' : ''}.');
    } catch (e) {
      snack(m, 'Could not read that file. Save it as CSV and try again.');
    }
  }

  Future<void> _export(List<Customer> list) async {
    final m = ScaffoldMessenger.of(context);
    if (list.isEmpty) return snack(m, 'No customers to export.');
    try {
      await exportCustomers(list);
    } catch (_) {
      snack(m, 'Could not export right now.');
    }
  }

  Widget _desk(List<Customer> all, List<Customer> list, int active) {
    if (view == 1) {
      return Material(
        color: deskBg,
        child: Column(children: [
          DeskHeader(title: 'Doors', subtitle: 'Follow-ups from the map', actions: [
            DeskButton('Customers', Icons.people_alt_outlined, onPressed: () => setState(() => view = 0)),
          ]),
          Expanded(child: ContactsScreen(onOpen: widget.onOpenHouse, embedded: true)),
        ]),
      );
    }
    final tags = {for (final c in all) ...c.tags}.toList()..sort();
    return Material(
      color: deskBg,
      child: Column(children: [
        DeskHeader(
          title: 'Customers',
          subtitle: '$active active · ${all.length} total',
          search: DeskSearch(
            controller: searchC,
            hint: 'Search ${all.length} customers by name, phone, email, address or tag',
            onChanged: (v) => setState(() => q = v.trim()),
          ),
          actions: [
            PopupMenuButton<Object?>(
              tooltip: 'Filter by stage',
              onSelected: (s) => setState(() {
                archivedOnly = s == 'archived';
                stage = s is Stage ? s : null;
              }),
              itemBuilder: (_) => [
                const PopupMenuItem(value: null, child: Text('Active (no Lost or Backburner)')),
                for (final s in Stage.values)
                  PopupMenuItem(value: s, child: Text('${s.label}  (${all.where((c) => c.stage == s && !c.isArchived).length})')),
                PopupMenuItem(value: 'archived', child: Text('Archived  (${all.where((c) => c.isArchived).length})')),
              ],
              child: IgnorePointer(
                child: DeskButton(archivedOnly ? 'Archived' : stage?.label ?? 'Active', Icons.filter_list_rounded, onPressed: () {}),
              ),
            ),
            if (tags.isNotEmpty)
              PopupMenuButton<String>(
                tooltip: 'Filter by tag',
                onSelected: (t) => setState(() {
                  q = t.isEmpty ? '' : t;
                  searchC.text = q;
                }),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: '', child: Text('Any tag')),
                  for (final t in tags) PopupMenuItem(value: t, child: Text(t)),
                ],
                child: IgnorePointer(child: DeskButton('Tags', Icons.sell_outlined, onPressed: () {})),
              ),
            DeskButton('Doors', Icons.location_on_outlined, onPressed: () => setState(() => view = 1)),
            DeskButton('Export CSV', Icons.download_rounded, onPressed: () => _export(list)),
            DeskButton('Import CSV', Icons.upload_file_rounded, onPressed: _import),
            DeskButton('Create Customer', Icons.person_add_alt_rounded, primary: true, onPressed: _add),
          ],
        ),
        Expanded(
          child: !crm.ready
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
              : DeskTable<Customer>(
                  rows: list,
                  onTap: _open,
                  // Most relevant first, like the phone; a column click sorts.
                  initialSort: -1,
                  empty: crm.error ?? (all.isEmpty ? 'No customers yet. Import a CSV or create one.' : 'Nobody matches.'),
                  cols: [
                    DeskCol('Name', flex: 3, sortBy: (c) => c.name.toLowerCase(), (c) => Row(children: [
                          Avatar(name: c.name, bg: c.stage.color.withValues(alpha: 0.14), fg: c.stage.color, size: 30),
                          const SizedBox(width: 10),
                          Expanded(child: cellText(c.name, bold: true)),
                        ])),
                    DeskCol('Stage', sortBy: (c) => c.stage.index, (c) => StatusPill(c.stage.label, c.stage.color)),
                    DeskCol('Phone', sortBy: (c) => c.phone, (c) => cellText(c.phone)),
                    DeskCol('Email', flex: 3, sortBy: (c) => c.email, (c) => cellText(c.email)),
                    DeskCol('Address', flex: 3, sortBy: (c) => c.fullAddress.toLowerCase(), (c) => cellText(c.fullAddress)),
                    DeskCol('Tags', (c) => cellText(c.tags.join(', '), color: C.ink2)),
                    DeskCol('Added', sortBy: (c) => c.createdAt, (c) => cellText(DateFormat('MMM d, y').format(c.createdAt), color: C.ink2)),
                  ],
                ),
        ),
      ]),
    );
  }

  Widget _chip(String label, Stage? s, int n) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: PillChip(n == 0 || s == null ? label : '$label  $n',
            on: !archivedOnly && stage == s,
            onTap: () => setState(() {
                  archivedOnly = false;
                  stage = s;
                })),
      );

  Widget _row(Customer c) => InkWell(
        onTap: () => _open(c),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(children: [
            Avatar(name: c.name, bg: c.stage.color.withValues(alpha: 0.14), fg: c.stage.color, size: 38),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  [
                    c.stage.label,
                    if (c.fullAddress.isNotEmpty) c.fullAddress,
                    if (c.lastContactAt != null) 'Contacted ${fmtDay(c.lastContactAt!)}',
                  ].join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, color: C.ink2),
                ),
              ]),
            ),
            const Icon(Icons.chevron_right_rounded, color: C.muted),
          ]),
        ),
      );
}

/// Most relevant first: follow-ups due today or overdue (oldest first),
/// then upcoming appointments (soonest), then the open pipeline, Sold,
/// Installed, Backburner and Lost, each most recently touched first.
List<Customer> byRelevance(Iterable<Customer> cs, [DateTime? now]) {
  final t = now ?? DateTime.now();
  final endOfDay = DateTime(t.year, t.month, t.day + 1);
  int tier(Customer c) {
    if (c.isArchived) return 7;
    if (c.stage.shelved) return c.stage == Stage.backburner ? 5 : 6;
    final f = c.followUpAt;
    if (f != null && f.isBefore(endOfDay) && c.nextStep.isNotEmpty) return 0;
    final a = c.apptAt;
    if (a != null && a.isAfter(t) && c.stage.open) return 1;
    return switch (c.stage) { Stage.sold => 3, Stage.installed => 4, _ => 2 };
  }

  final list = cs.toList();
  final tiers = {for (final c in list) c.id: tier(c)};
  list.sort((a, b) {
    final ta = tiers[a.id]!, tb = tiers[b.id]!;
    if (ta != tb) return ta.compareTo(tb);
    if (ta == 0) return a.followUpAt!.compareTo(b.followUpAt!);
    if (ta == 1) return a.apptAt!.compareTo(b.apptAt!);
    return b.updatedAt.compareTo(a.updatedAt);
  });
  return list;
}
