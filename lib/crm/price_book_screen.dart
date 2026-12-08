import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer_screen.dart' show PageBar;
import 'desk.dart';
import 'line_editor.dart';
import 'quote.dart';
import 'sales.dart';

/// The price list quotes are built from. Managers edit it; closers pick from it.
class PriceBookScreen extends StatelessWidget {
  const PriceBookScreen({super.key});

  Future<void> _edit(BuildContext context, PriceItem p) async {
    final r = await editLine(
      context,
      QuoteLine.from(p),
      canRemove: p.id.isNotEmpty,
    );
    if (!context.mounted) return;
    final m = ScaffoldMessenger.of(context);
    if (r is LineRemoved) await sales.deletePrice(p);
    if (r is LineSaved) {
      p
        ..name = r.line.name
        ..description = r.line.description
        ..unit = r.line.unit
        ..rate = r.line.rate
        ..image = r.line.image
        ..seasonal = r.line.seasonal;
      final err = await sales.savePrice(p);
      if (err != null) snack(m, err);
    }
  }

  /// Saves the list in its dragged order. Quotes pick from it in this order.
  Future<void> _reorder(BuildContext context, List<PriceItem> list, int from, int to) async {
    final m = ScaffoldMessenger.of(context);
    final l = [...list];
    reorder(l, from, to);
    final err = await sales.reorderPrices(l);
    if (err != null) snack(m, err);
  }

  @override
  Widget build(BuildContext context) => isDesk(context) ? _desk(context) : _phone(context);

  Widget _desk(BuildContext context) => ListenableBuilder(
        listenable: sales,
        builder: (context, _) {
          final list = sales.prices;
          final unpriced = list.where((p) => p.rate == 0).length;
          return Material(
            color: deskBg,
            child: Column(children: [
              DeskHeader(
                title: 'Price List',
                subtitle: '${list.length} items${unpriced > 0 ? ', $unpriced still \$0' : ''}'
                    '${team.runsCrm && list.length > 1 ? '. Drag to put them in order.' : ''}',
                actions: [
                  if (team.runsCrm)
                    DeskButton('Add Item', Icons.add_rounded,
                        primary: true, onPressed: () => _edit(context, PriceItem(id: ''))),
                ],
              ),
              Expanded(
                child: DeskTable<PriceItem>(
                  rows: list,
                  onTap: (p) => team.runsCrm ? _edit(context, p) : null,
                  // The order here is the order in the line picker.
                  onReorder: team.runsCrm ? (a, b) => _reorder(context, list, a, b) : null,
                  empty: 'No prices yet. Add your lighting per foot, controllers, power runs and fees.',
                  cols: [
                    DeskCol('Item', flex: 3, sortBy: (p) => p.name.toLowerCase(), (p) => cellText(p.name, bold: true)),
                    DeskCol('Description', flex: 3, (p) => cellText(p.description, color: C.ink2)),
                    DeskCol('Unit', flex: 1, sortBy: (p) => p.unit, (p) => cellText(p.unit)),
                    DeskCol(
                        'Price',
                        alignEnd: true,
                        sortBy: (p) => p.rate,
                        (p) => p.rate == 0
                            ? const StatusPill('Set price', Color(0xFFE5484D))
                            : cellText('${money(p.rate)} ${unitLabel(p.unit)}', bold: true)),
                  ],
                ),
              ),
            ]),
          );
        },
      );

  Widget _phone(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: sales,
            builder: (context, _) {
              final list = sales.prices;
              return Column(children: [
                PageBar(
                  'Price List',
                  action: team.runsCrm
                      ? IconButton(
                          onPressed: () => _edit(context, PriceItem(id: '')),
                          icon: const Icon(Icons.add_rounded, color: C.blue, size: 28),
                        )
                      : null,
                ),
                Expanded(
                  child: list.isEmpty
                      ? ListView(children: const [
                          EmptyState('No prices yet.\nAdd your lighting per foot, controllers,\npower runs and fees.'),
                        ])
                      : ReorderableListView.builder(
                          buildDefaultDragHandles: false,
                          itemCount: list.length,
                          onReorderItem: (a, b) => _reorder(context, list, a, b),
                          itemBuilder: (_, i) {
                            final p = list[i];
                            return ListTile(
                              key: ObjectKey(p),
                              shape: const Border(bottom: BorderSide(color: C.line)),
                              leading: team.runsCrm && list.length > 1 ? dragGrip(i) : null,
                              minLeadingWidth: 0,
                              title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: p.description.isEmpty ? null : Text(p.description),
                              trailing: Text('${money(p.rate)} ${unitLabel(p.unit)}',
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                              onTap: team.runsCrm ? () => _edit(context, p) : null,
                            );
                          },
                        ),
                ),
              ]);
            },
          ),
        ),
      );
}
