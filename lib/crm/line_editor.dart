import 'package:flutter/material.dart';

import '../theme.dart';
import 'measure_screen.dart';
import 'quote.dart';
import 'sales.dart';
import 'package:image_picker/image_picker.dart';
import 'quote_photos.dart';
import '../utils.dart';

/// Result of the line sheet: a line to keep, or a request to remove it.
sealed class LineEdit {}

class LineSaved extends LineEdit {
  final QuoteLine line;
  LineSaved(this.line);
}

class LineRemoved extends LineEdit {}

/// Pick a price-list item to start a line from. Null = custom line.
Future<PriceItem?> pickPrice(BuildContext context) => showSheet<PriceItem?>(
      context,
      (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            grabHandle(),
            const Text('Add a line', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final p in sales.prices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: p.description.isEmpty ? null : Text(p.description, maxLines: 1),
                    trailing: Text('${money(p.rate)} ${unitLabel(p.unit)}'),
                    onTap: () => Navigator.pop(ctx, p),
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.edit_outlined, color: C.blue),
                  title: const Text('Custom line', style: TextStyle(color: C.blue, fontWeight: FontWeight.w600)),
                  subtitle:
                      sales.prices.isEmpty ? const Text('Tip: managers can set up a price list in Account') : null,
                  onTap: () => Navigator.pop(ctx, PriceItem(id: '', unit: 'each')),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );

/// Edit one line: name, how many, price. Feet for lighting runs, which can
/// be measured on satellite imagery around [near] / [address] (the house).
Future<LineEdit?> editLine(BuildContext context, QuoteLine start,
        {bool canRemove = true, (double, double)? near, String address = ''}) =>
    showSheet<LineEdit>(context, (ctx) => _LineSheet(start: start, canRemove: canRemove, near: near, address: address));

class _LineSheet extends StatefulWidget {
  final QuoteLine start;
  final bool canRemove;
  final (double, double)? near;
  final String address;
  const _LineSheet({required this.start, required this.canRemove, this.near, this.address = ''});
  @override
  State<_LineSheet> createState() => _LineSheetState();
}

class _LineSheetState extends State<_LineSheet> {
  late final l = widget.start.copy();
  late final nameC = TextEditingController(text: l.name);
  late final descC = TextEditingController(text: l.description);
  late final qtyC = TextEditingController(text: fmtQty(l.qty));
  late final rateC = TextEditingController(text: l.rate == 0 ? '' : (l.rate / 100).toStringAsFixed(2));
  bool uploading = false;

  Future<void> _picture() async {
    final m = ScaffoldMessenger.of(context);
    setState(() => uploading = true);
    try {
      final url = await uploadQuotePhoto(ImageSource.gallery);
      if (url.isNotEmpty && mounted) setState(() => l.image = url);
    } catch (e) {
      snack(m, '$e');
    } finally {
      if (mounted) setState(() => uploading = false);
    }
  }

  @override
  void dispose() {
    for (final c in [nameC, descC, qtyC, rateC]) {
      c.dispose();
    }
    super.dispose();
  }

  QuoteLine get _current => QuoteLine(
        name: nameC.text.trim(),
        description: descC.text.trim(),
        unit: l.unit,
        qty: double.tryParse(qtyC.text.trim()) ?? 0,
        rate: parseMoney(rateC.text) ?? 0,
        image: l.image,
        seasonal: l.seasonal,
      );

  @override
  Widget build(BuildContext context) {
    final cur = _current;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          grabHandle(),
          const FieldLabel('Item', top: 0),
          TextField(
              controller: nameC, textCapitalization: TextCapitalization.sentences, onChanged: (_) => setState(() {})),
          const FieldLabel('Description (shown to the customer)'),
          TextField(controller: descC, minLines: 1, maxLines: 3, textCapitalization: TextCapitalization.sentences),
          const FieldLabel('Picture (optional, shown to the customer)'),
          Row(children: [
            if (l.image.isNotEmpty) ...[
              InkWell(
                onTap: () => showPhoto(context, l.image),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(l.image,
                      cacheWidth: 192,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox(width: 64, height: 64)),
                ),
              ),
              const SizedBox(width: 8),
            ],
            TextButton.icon(
              onPressed: uploading ? null : _picture,
              icon: uploading
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.add_photo_alternate_outlined),
              label: Text(l.image.isEmpty ? 'Add picture' : 'Change'),
            ),
            if (l.image.isNotEmpty)
              TextButton(
                  onPressed: () => setState(() => l.image = ''),
                  child: const Text('Remove', style: TextStyle(color: C.red))),
          ]),
          const FieldLabel('Priced'),
          Seg(
            options: const ['Per foot', 'Each', 'Flat'],
            selected: units.indexOf(l.unit),
            onTap: (i) => setState(() {
              l.unit = units[i];
              if (l.unit == 'flat') qtyC.text = '1';
            }),
          ),
          Row(children: [
            if (l.unit != 'flat') ...[
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FieldLabel(l.unit == 'ft' ? 'Feet' : 'Quantity'),
                  TextField(
                    controller: qtyC,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                  ),
                ]),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                FieldLabel(l.unit == 'ft' ? 'Price per foot' : (l.unit == 'flat' ? 'Price' : 'Price each')),
                TextField(
                  controller: rateC,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(prefixText: '\$ '),
                  onChanged: (_) => setState(() {}),
                ),
              ]),
            ),
          ]),
          if (l.unit == 'ft')
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final ft = await measureFeet(context, near: widget.near, address: widget.address);
                  if (ft != null && mounted) setState(() => qtyC.text = '$ft');
                },
                icon: const Icon(Icons.straighten_rounded),
                label: const Text('Measure on map'),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: l.seasonal,
            onChanged: (v) => setState(() => l.seasonal = v),
            title: const Text('Seasonal', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Hung and taken down every year. When a quote with this is approved, the customer '
                'goes on the seasonal list for next year and gets the seasonal service agreement.'),
          ),
          const SizedBox(height: 4),
          Text('Line total ${money(cur.total)}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          // Read the fields at tap time: the description box does not rebuild on
          // each keystroke, so [cur] can be stale.
          PrimaryButton('Save line',
              onTap: cur.name.isEmpty ? null : () => Navigator.pop(context, LineSaved(_current))),
          if (widget.canRemove)
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(context, LineRemoved()),
                child: const Text('Remove line', style: TextStyle(color: C.red)),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Moves the item at [from] to [to], as onReorderItem reports a drop.
void reorder<T>(List<T> list, int from, int to) => list.insert(to, list.removeAt(from));

/// The grip a row in a reorderable list is dragged by.
Widget dragGrip(int index) => ReorderableDragStartListener(
      index: index,
      child: const MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: Padding(
          padding: EdgeInsets.fromLTRB(0, 10, 8, 10),
          child: Icon(Icons.drag_indicator_rounded, color: C.muted, size: 20),
        ),
      ),
    );

/// One row per item, dragged into a new order by their grips (see
/// [dragGrip]). For short lists inside a scrolling page.
Widget reorderableRows(List<Object> items,
        {required void Function(int, int) onMove, required Widget Function(int) row}) =>
    ReorderableListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      padding: EdgeInsets.zero,
      onReorderItem: onMove,
      children: [for (var j = 0; j < items.length; j++) KeyedSubtree(key: ObjectKey(items[j]), child: row(j))],
    );

/// Simple "Name ... $total" row with the math under it.
class LineRow extends StatelessWidget {
  final QuoteLine line;
  final VoidCallback? onTap;

  /// Before the line, e.g. its drag grip.
  final Widget? lead;
  const LineRow(this.line, {super.key, this.onTap, this.lead});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (lead != null) lead!,
            if (line.image.isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(line.image,
                    cacheWidth: 132,
                    width: 44,
                    height: 44,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox(width: 44, height: 44)),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(line.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                if (line.description.isNotEmpty)
                  Text(line.description, style: const TextStyle(fontSize: 13, color: C.ink2)),
                if (line.unit != 'flat')
                  Text('${fmtQty(line.qty)} ${line.unit == 'ft' ? 'ft' : ''} × ${money(line.rate)}',
                      style: const TextStyle(fontSize: 13, color: C.muted)),
              ]),
            ),
            Text(money(line.total), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ]),
        ),
      );
}

/// Label on the left, amount on the right.
Widget sumRow(String k, String v, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(
            child: Text(k,
                style: TextStyle(fontSize: bold ? 17 : 15, fontWeight: bold ? FontWeight.w700 : FontWeight.w400))),
        Text(v, style: TextStyle(fontSize: bold ? 17 : 15, fontWeight: bold ? FontWeight.w700 : FontWeight.w500)),
      ]),
    );
