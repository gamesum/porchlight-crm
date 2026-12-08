import 'package:flutter/material.dart';

import '../theme.dart';
import 'customer_screen.dart' show PageBar;
import 'quote.dart';

/// Every option and line of a quote on one page: names, feet and prices
/// typed straight in, totals updating as you go. Edits the quote in place;
/// the quote editor saves it (Done goes back there).
class QuoteGridScreen extends StatefulWidget {
  final Quote q;
  const QuoteGridScreen({super.key, required this.q});
  @override
  State<QuoteGridScreen> createState() => _QuoteGridScreenState();
}

class _QuoteGridScreenState extends State<QuoteGridScreen> {
  Quote get q => widget.q;

  static String _cents(int c) => (c / 100).toStringAsFixed(c % 100 == 0 ? 0 : 2);

  Widget _num(Object key, String value, String label, ValueChanged<String> onChanged, {String? prefix, String? suffix}) =>
      TextFormField(
        key: ValueKey(key),
        initialValue: value,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textAlign: TextAlign.right,
        decoration: InputDecoration(isDense: true, labelText: label, prefixText: prefix, suffixText: suffix),
        onChanged: (v) => setState(() => onChanged(v)),
      );

  Widget _line(QuoteOption o, QuoteLine l) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            flex: 5,
            child: TextFormField(
              key: ValueKey((l, 'name')),
              initialValue: l.name,
              decoration: const InputDecoration(isDense: true, labelText: 'Line'),
              onChanged: (v) => l.name = v,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: l.unit == 'flat'
                ? const Padding(padding: EdgeInsets.only(bottom: 10), child: Text('flat', textAlign: TextAlign.right, style: TextStyle(color: C.muted)))
                : _num((l, 'qty'), fmtQty(l.qty), l.unit == 'ft' ? 'Feet' : 'Qty',
                    (v) => l.qty = double.tryParse(v.trim()) ?? 0, suffix: l.unit == 'ft' ? 'ft' : null),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: _num((l, 'rate'), _cents(l.rate), l.unit == 'flat' ? 'Price' : 'Each', (v) => l.rate = parseMoney(v) ?? 0, prefix: '\$'),
          ),
          SizedBox(
            width: 96,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(money(l.total), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
          IconButton(
            tooltip: 'Remove line',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 18, color: C.ink2),
            onPressed: () => setState(() => o.lines.remove(l)),
          ),
        ]),
      );

  Widget _option(QuoteOption o) => Container(
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (o.group.isNotEmpty)
            Text('Part of ${o.group}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: C.blue)),
          Row(children: [
            Expanded(
              child: TextFormField(
                key: ValueKey((o, 'name')),
                initialValue: o.name,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                decoration: const InputDecoration(isDense: true, labelText: 'Option'),
                onChanged: (v) => o.name = v,
              ),
            ),
            const SizedBox(width: 12),
            Text(money(q.total(o)), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(width: 8),
          ]),
          for (final l in o.lines) _line(o, l),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => o.lines.add(QuoteLine())),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add line'),
            ),
          ),
          if (q.discountOf(o) > 0)
            Text('Discount ${money(q.discountOf(o))} included${q.taxPct > 0 ? ', with tax' : ''}.',
                textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5, color: C.ink2)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final all = q.isList && q.options.length > 1 ? q.combined(List.generate(q.options.length, (i) => i)) : null;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(children: [
          PageBar('Edit all', action: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done', style: TextStyle(fontSize: 18, color: C.blue)))),
          Expanded(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
              children: [
                const Text('Type feet and prices straight in. Totals update as you go; Save on the quote keeps them.',
                    style: TextStyle(fontSize: 13, color: C.muted)),
                for (final o in q.options) _option(o),
                if (all != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Row(children: [
                      const Expanded(child: Text('All options together', style: TextStyle(fontWeight: FontWeight.w700))),
                      Text(money(q.total(all)), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                    ]),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}
