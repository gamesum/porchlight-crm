import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show PageBar;
import 'email_screens.dart';
import 'invoice.dart';
import 'invoice_screen.dart';
import 'jobs.dart';
import 'line_editor.dart';
import 'quote_photos.dart';
import 'quote.dart';
import 'quote_grid.dart';
import 'sales.dart';

/// Build or edit an options quote. Pops with the saved quote.
class QuoteEditScreen extends StatefulWidget {
  final Quote quote;
  const QuoteEditScreen({super.key, required this.quote});

  /// A fresh quote for [c] with three empty options to fill in.
  static Quote blank(Customer c) => Quote(
        id: '',
        customerId: c.id,
        customerName: c.name,
        taxPct: sales.settings.taxPct,
        depositPct: sales.settings.depositPct,
        mode: 'list',
        // Website leads found us; everyone else met a rep at their door.
        homeSale: !onlineSource(c.source),
        validUntil: DateTime.now().add(Duration(days: sales.settings.quoteValidDays)),
        options: [QuoteOption(name: 'Option 1'), QuoteOption(name: 'Option 2'), QuoteOption(name: 'Option 3')],
      );

  @override
  State<QuoteEditScreen> createState() => _QuoteEditScreenState();
}

class _QuoteEditScreenState extends State<QuoteEditScreen> {
  late final q = widget.quote.copy();
  late final taxC = TextEditingController(text: q.taxPct == 0 ? '' : fmtQty(q.taxPct));
  late bool depFlat = q.depositAmount > 0;
  late final depC =
      TextEditingController(text: depFlat ? (q.depositAmount / 100).toStringAsFixed(0) : '${q.depositPct}');

  /// Reads the deposit box into the quote: dollars when [depFlat], else percent.
  void _readDeposit() {
    if (depFlat) {
      q.depositAmount = max(0, parseMoney(depC.text) ?? 0);
    } else {
      q
        ..depositAmount = 0
        ..depositPct = (int.tryParse(depC.text.trim()) ?? 0).clamp(0, 100);
    }
  }

  late final msgC = TextEditingController(text: q.message);

  /// The discount on the whole quote: dollars when [discFlat], else percent.
  late bool discFlat = q.discountAmount > 0;
  late final discC = TextEditingController(
      text: discFlat ? (q.discountAmount / 100).toStringAsFixed(2) : (q.discountPct == 0 ? '' : fmtQty(q.discountPct)));
  late final discLabelC = TextEditingController(text: q.discountLabel);

  void _readDiscount() {
    if (discFlat) {
      q
        ..discountPct = 0
        ..discountAmount = max(0, parseMoney(discC.text) ?? 0);
    } else {
      q
        ..discountAmount = 0
        ..discountPct = (double.tryParse(discC.text.trim()) ?? 0).clamp(0, 100).toDouble();
    }
  }

  bool busy = false;
  int uploading = -1; // option whose photo is uploading
  bool coverBusy = false; // the home picture is uploading

  /// The home picture at the top of the quote: their house with the lights rendered.
  Future<void> _pickCover() async {
    final src = await pickPhotoSource(context);
    if (src == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    setState(() => coverBusy = true);
    try {
      final url = await uploadQuotePhoto(src);
      if (url.isNotEmpty) q.coverUrl = url;
    } catch (e) {
      snack(m, '$e');
    }
    if (mounted) setState(() => coverBusy = false);
  }

  Widget _coverPicker() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const FieldLabel('Home picture (top of the quote)'),
        if (q.coverUrl.isNotEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Image.network(q.coverUrl, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(color: C.field, child: const Icon(Icons.broken_image_outlined))),
            ),
          ),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(
            onPressed: coverBusy ? null : _pickCover,
            icon: coverBusy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add_photo_alternate_outlined),
            label: Text(coverBusy ? 'Uploading…' : (q.coverUrl.isEmpty ? 'Add home picture' : 'Replace')),
          ),
          if (q.coverUrl.isNotEmpty && !coverBusy)
            TextButton(onPressed: () => setState(() => q.coverUrl = ''), child: const Text('Remove')),
        ]),
        if (q.coverUrl.isEmpty)
          const Text('Their house with the lights rendered. It shows large at the top of the quote they open.',
              style: TextStyle(fontSize: 12.5, color: C.muted)),
      ]);

  Future<void> _addPhoto(QuoteOption o, int i) async {
    final src = await pickPhotoSource(context);
    if (src == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    setState(() => uploading = i);
    try {
      final url = await uploadQuotePhoto(src);
      if (url.isNotEmpty) o.photos.add(url);
    } catch (e) {
      snack(m, '$e');
    }
    if (mounted) setState(() => uploading = -1);
  }

  @override
  void dispose() {
    for (final c in [taxC, depC, msgC, discC, discLabelC]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The house, so Measure on map opens over it.
  Customer? get _house => crm.customers[q.customerId];
  (double, double)? get _near {
    final c = _house;
    return c?.lat == null || c?.lng == null ? null : (c!.lat!, c.lng!);
  }

  Future<void> _addLine(QuoteOption o) async {
    final p = await pickPrice(context);
    if (p == null || !mounted) return;
    final r = await editLine(context, QuoteLine.from(p, qty: p.unit == 'ft' ? 0 : 1),
        canRemove: false, near: _near, address: _house?.fullAddress ?? '');
    if (r is LineSaved) setState(() => o.lines.add(r.line));
  }

  Future<void> _editLine(QuoteOption o, int i) async {
    final r = await editLine(context, o.lines[i], near: _near, address: _house?.fullAddress ?? '');
    setState(() {
      if (r is LineSaved) o.lines[i] = r.line;
      if (r is LineRemoved) o.lines.removeAt(i);
    });
  }

  /// A price agreed with the customer: the option's own discount is set so
  /// the total comes to exactly that, on top of the quote's discount.
  /// A price agreed for everything on a list quote: the options' own
  /// discounts are set so all of them together come to exactly that.
  Future<void> _setAllTotal() async {
    final all = q.combined(List.generate(q.options.length, (i) => i));
    final now = q.total(all);
    final had = q.options.any((o) => o.discount > 0);
    final c = TextEditingController(text: (now / 100).toStringAsFixed(now % 100 == 0 ? 0 : 2));
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Set the total for the whole quote'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('All options together are now ${money(now)}. Type the price you agreed on; the difference comes off each '
              'option in proportion to its price${q.taxPct > 0 ? ', before tax' : ''}.',
              style: const TextStyle(color: C.ink2)),
          const SizedBox(height: 10),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Total for everything', prefixText: '\$ '),
            onSubmitted: (_) => Navigator.pop(ctx, parseMoney(c.text)),
          ),
          if (had)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text("Replaces the options' own discounts.", style: TextStyle(fontSize: 12.5, color: C.muted)),
            ),
        ]),
        actions: [
          if (had) TextButton(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Undo deal')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, parseMoney(c.text)), child: const Text('Set')),
        ],
      ),
    );
    c.dispose();
    if (v == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    if (v == -1) {
      setState(() {
        for (final o in q.options) {
          o.discount = 0;
        }
      });
      return snack(m, 'Back to ${money(q.total(q.combined(List.generate(q.options.length, (i) => i))))}.');
    }
    final ds = q.discountsForTotal(v);
    if (ds == null) {
      return snack(m, 'That total is out of range: above the price before discounts, or below what can come off.');
    }
    setState(() {
      for (var i = 0; i < q.options.length; i++) {
        q.options[i].discount = ds[i];
      }
    });
    final got = q.total(q.combined(List.generate(q.options.length, (i) => i)));
    snack(m, got == v ? 'Total for everything set to ${money(got)}.' : 'Tax rounding: total set to ${money(got)}.');
  }

  Future<void> _setTotal(QuoteOption o) async {
    final now = q.total(o);
    final c = TextEditingController(text: (now / 100).toStringAsFixed(now % 100 == 0 ? 0 : 2));
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Set the total'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Now ${money(now)}. Type the price you agreed on; the difference comes off this option as extra discount'
              '${q.taxPct > 0 ? ', before tax' : ''}.',
              style: const TextStyle(color: C.ink2)),
          const SizedBox(height: 10),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Total', prefixText: '\$ '),
            onSubmitted: (_) => Navigator.pop(ctx, parseMoney(c.text)),
          ),
          if (o.discount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Replaces this option\'s ${money(o.discount)} discount.', style: const TextStyle(fontSize: 12.5, color: C.muted)),
            ),
        ]),
        actions: [
          if (o.discount > 0) TextButton(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Undo deal')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, parseMoney(c.text)), child: const Text('Set')),
        ],
      ),
    );
    c.dispose();
    if (v == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    if (v == -1) {
      setState(() => o.discount = 0);
      return snack(m, 'Back to ${money(q.total(o))}.');
    }
    final d = q.discountForTotal(o, v);
    if (d == null) {
      return snack(m, v > q.total(QuoteOption(lines: o.lines, whole: o.whole))
          ? 'That is more than the price before this option\'s discount.'
          : 'That is less than this option can go.');
    }
    setState(() => o.discount = d);
    final got = q.total(o);
    snack(m, got == v ? 'Total set to ${money(got)}.' : 'Tax rounding: total set to ${money(got)}.');
  }

  /// Splits option [i] into parts of one area: it becomes "<name> upper"
  /// (its lines stay) and an empty "<name> lower" follows it. The customer
  /// keeps either part or both; each is priced on its own.
  void _split(int i) {
    final o = q.options[i];
    final area = o.name.trim().isEmpty ? 'Option ${i + 1}' : o.name.trim();
    setState(() {
      o
        ..group = area
        ..name = '$area upper';
      q.options.insert(i + 1, QuoteOption(name: '$area lower', group: area));
    });
  }

  /// One more part after the last part of option [i]'s area.
  void _addPart(int i) {
    final g = q.options[i].group;
    var last = i;
    while (last + 1 < q.options.length && q.options[last + 1].group == g) {
      last++;
    }
    final n = q.options.where((o) => o.group == g).length + 1;
    setState(() => q.options.insert(last + 1, QuoteOption(name: '$g part $n', group: g)));
  }

  Future<void> _optionMenu(int i) async {
    final o = q.options[i];
    final nameC = TextEditingController(text: o.name);
    final noteC = TextEditingController(text: o.note);
    final discC = TextEditingController(text: o.discount == 0 ? '' : (o.discount / 100).toStringAsFixed(2));
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Option'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: nameC, decoration: const InputDecoration(labelText: 'Name, e.g. Front of house')),
            const SizedBox(height: 10),
            TextField(controller: noteC, maxLines: 3, decoration: const InputDecoration(labelText: 'Note to customer')),
            const SizedBox(height: 10),
            TextField(
              controller: discC,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Discount on this option', prefixText: '\$ '),
            ),
          ]),
        ),
        actions: [
          if (q.options.length > 1)
            TextButton(
                onPressed: () => Navigator.pop(ctx, 'remove'),
                child: const Text('Remove', style: TextStyle(color: C.red))),
          TextButton(onPressed: () => Navigator.pop(ctx, 'copy'), child: const Text('Duplicate')),
          if (o.group.isEmpty && q.isList && q.options.length < maxQuoteOptions)
            TextButton(onPressed: () => Navigator.pop(ctx, 'split'), child: const Text('Split into parts')),
          if (o.group.isNotEmpty) TextButton(onPressed: () => Navigator.pop(ctx, 'unsplit'), child: const Text('Not a part')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'ok'), child: const Text('Done')),
        ],
      ),
    );
    setState(() {
      o
        ..name = nameC.text.trim().isEmpty ? o.name : nameC.text.trim()
        ..note = noteC.text.trim()
        ..discount = parseMoney(discC.text) ?? 0;
      if (r == 'remove') q.options.removeAt(i);
      if (r == 'unsplit') o.group = '';
      if (r == 'copy' && q.options.length < maxQuoteOptions) {
        q.options.insert(i + 1, o.copy()..name = '${o.name} (copy)');
      }
    });
    for (final c in [nameC, noteC, discC]) {
      c.dispose();
    }
    if (r == 'split') _split(i);
  }

  Future<void> _saveTemplate() async {
    q.message = msgC.text.trim();
    await saveQuoteTemplate(context, q);
  }

  Future<void> _save() async {
    if (busy) return;
    final m = ScaffoldMessenger.of(context);
    q.options.removeWhere((o) => o.lines.isEmpty && q.options.length > 1);
    if (q.options.every((o) => o.lines.isEmpty)) {
      snack(m, 'Add at least one line to an option.');
      return;
    }
    q
      ..taxPct = double.tryParse(taxC.text.trim()) ?? 0
      ..message = msgC.text.trim()
      ..discountLabel = discLabelC.text.trim();
    _readDeposit();
    _readDiscount();
    setState(() => busy = true);
    final err = await sales.saveQuote(q);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      snack(m, err);
      return;
    }
    Navigator.pop(context, q);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            PageBar(
              q.number.isEmpty ? 'New Quote' : 'Quote ${q.number}',
              action: TextButton(
                onPressed: busy ? null : _save,
                child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
              ),
            ),
            Expanded(
              child: CustomScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.list(children: [
                      Text(q.customerName, style: const TextStyle(fontSize: 15, color: C.ink2)),
                      const SizedBox(height: 4),
                      Text(
                          q.isList
                              ? 'The customer keeps any of these options. Each is priced on its own.'
                              : 'The customer picks one option.',
                          style: const TextStyle(fontSize: 13, color: C.muted)),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () async {
                            await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => QuoteGridScreen(q: q)));
                            if (mounted) setState(() {});
                          },
                          icon: const Icon(Icons.table_rows_outlined, size: 18),
                          label: const Text('Edit all in a list (feet and prices)'),
                        ),
                      ),
                      if (q.number.isEmpty && sales.templateList.isNotEmpty) ...[
                        const FieldLabel('Start from a template'),
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final t in sales.templateList)
                            PillChip(t.name, onTap: () {
                              setState(() => t.applyTo(q));
                              msgC.text = q.message;
                            }),
                        ]),
                      ],
                    ]),
                  ),
                  // Options drag into a new order by the grip by their name.
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      itemCount: q.options.length,
                      onReorderItem: (a, b) => setState(() => reorder(q.options, a, b)),
                      proxyDecorator: (child, _, __) => Material(
                        color: Colors.white,
                        elevation: 6,
                        borderRadius: BorderRadius.circular(14),
                        child: child,
                      ),
                      itemBuilder: (_, i) => KeyedSubtree(key: ObjectKey(q.options[i]), child: _option(i)),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                    sliver: SliverList.list(children: [
                      if (q.options.length < maxQuoteOptions)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: OutlinedButton.icon(
                            onPressed: () =>
                                setState(() => q.options.add(QuoteOption(name: 'Option ${q.options.length + 1}'))),
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Add option'),
                          ),
                        ),
                      if (!q.isList || q.addons.isNotEmpty) _addons(),
                      _discount(),
                      if (q.isList && q.options.length > 1) ...[
                        const SizedBox(height: 12),
                        ...allTogether(q),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: _setAllTotal,
                            icon: const Icon(Icons.handshake_outlined, size: 18),
                            label: const Text('Set total for the whole quote'),
                          ),
                        ),
                      ],
                      Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const FieldLabel('Sales tax %'),
                            TextField(
                              controller: taxC,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              onChanged: (_) => setState(() => q.taxPct = double.tryParse(taxC.text.trim()) ?? 0),
                            ),
                          ]),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              const Expanded(child: FieldLabel('Deposit')),
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: SegmentedButton<bool>(
                                  showSelectedIcon: false,
                                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                                  segments: const [
                                    ButtonSegment(value: false, label: Text('%')),
                                    ButtonSegment(value: true, label: Text(r'$')),
                                  ],
                                  selected: {depFlat},
                                  onSelectionChanged: (v) => setState(() {
                                    depFlat = v.first;
                                    depC.text = depFlat ? '' : '${sales.settings.depositPct}';
                                    _readDeposit();
                                  }),
                                ),
                              ),
                            ]),
                            TextField(
                              controller: depC,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(
                                prefixText: depFlat ? r'$ ' : null,
                                suffixText: depFlat ? null : '%',
                                hintText: depFlat ? '500' : '50',
                              ),
                              onChanged: (_) => setState(_readDeposit),
                            ),
                          ]),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: q.homeSale,
                        onChanged: (v) => setState(() => q.homeSale = v),
                        title:
                            const Text('Sold in person at their home', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                          'Door knock or a rep closing at the house. These sales get the 3-day right to cancel. '
                          'Turn off only when the customer approves on their own from the link, with no rep at the house. '
                          'Approving on your device always counts as in person.',
                          style: TextStyle(fontSize: 12.5, color: C.muted),
                        ),
                      ),
                      const FieldLabel('Valid until'),
                      pickerBox(q.validUntil == null ? 'No expiry' : fmtDay(q.validUntil!), () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: q.validUntil ?? DateTime.now().add(const Duration(days: 30)),
                          firstDate: DateTime.now(),
                          lastDate: DateTime.now().add(const Duration(days: 365)),
                        );
                        if (d != null) setState(() => q.validUntil = d);
                      }),
                      _coverPicker(),
                      const FieldLabel('Message to customer'),
                      TextField(
                        controller: msgC,
                        minLines: 2,
                        maxLines: 6,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(hintText: 'Thanks for having us out! Here are your options.'),
                      ),
                      const SizedBox(height: 20),
                      PrimaryButton(busy ? 'Saving…' : 'Save Quote', onTap: busy ? null : _save),
                      Center(
                        child: TextButton.icon(
                          onPressed: _saveTemplate,
                          icon: const Icon(Icons.bookmark_add_outlined),
                          label: const Text('Save as template'),
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
          ]),
        ),
      );

  /// A discount on the whole quote, on top of any option's own. The customer
  /// sees the price, the discount (by its label) and what they pay.
  Widget _discount() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: FieldLabel('Discount on the whole quote')),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: false, label: Text('%')),
                ButtonSegment(value: true, label: Text(r'$')),
              ],
              selected: {discFlat},
              onSelectionChanged: (v) => setState(() {
                discFlat = v.first;
                discC.clear();
                _readDiscount();
              }),
            ),
          ),
        ]),
        Row(children: [
          Expanded(
            child: TextField(
              controller: discC,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                prefixText: discFlat ? r'$ ' : null,
                suffixText: discFlat ? null : '%',
                hintText: discFlat ? '500' : '10',
              ),
              onChanged: (_) => setState(_readDiscount),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: TextField(
              controller: discLabelC,
              maxLength: 60,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Shown as, e.g. Fall promo', counterText: ''),
              onChanged: (v) => setState(() => q.discountLabel = v.trim()),
            ),
          ),
        ]),
        if (q.isList && discFlat && q.discountAmount > 0)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('A dollar discount comes off the options the customer keeps, together, not off each one.',
                style: TextStyle(fontSize: 12.5, color: C.muted)),
          ),
      ]);

  /// Extras the customer can tick on top of whichever option they pick.
  Widget _addons() => Container(
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
        decoration: BoxDecoration(
          color: const Color(0xFFFAFBFC),
          border: Border.all(color: C.line),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Optional add-ons', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const Text('The customer can tick these on top of any option.',
              style: TextStyle(fontSize: 13, color: C.muted)),
          reorderableRows(
            q.addons,
            onMove: (a, b) => setState(() => reorder(q.addons, a, b)),
            row: (j) => LineRow(q.addons[j], lead: q.addons.length > 1 ? dragGrip(j) : null, onTap: () async {
              final r = await editLine(context, q.addons[j], near: _near, address: _house?.fullAddress ?? '');
              setState(() {
                if (r is LineSaved) q.addons[j] = r.line;
                if (r is LineRemoved) q.addons.removeAt(j);
              });
            }),
          ),
          if (q.addons.length < 20)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final p = await pickPrice(context);
                  if (p == null || !mounted) return;
                  final r = await editLine(context, QuoteLine.from(p, qty: p.unit == 'ft' ? 0 : 1),
                      canRemove: false, near: _near, address: _house?.fullAddress ?? '');
                  if (r is LineSaved) setState(() => q.addons.add(r.line));
                },
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('Add an add-on'),
              ),
            ),
        ]),
      );

  Widget _option(int i) {
    final o = q.options[i];
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (q.options.length > 1) dragGrip(i),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (o.group.isNotEmpty)
                Text('Part of ${o.group}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: C.blue)),
              Text(o.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ]),
          ),
          if (o.group.isNotEmpty && q.options.length < maxQuoteOptions)
            TextButton(onPressed: () => _addPart(i), child: const Text('Add part')),
          IconButton(onPressed: () => _optionMenu(i), icon: const Icon(Icons.more_horiz_rounded)),
        ]),
        if (o.note.isNotEmpty) Text(o.note, style: const TextStyle(fontSize: 13, color: C.ink2)),
        PhotoStrip(
          urls: o.photos,
          busy: uploading == i,
          // The stored file stays: the saved quote may still show it until
          // this edit is saved.
          onRemove: (u) => setState(() => o.photos.remove(u)),
          onAdd: o.photos.length >= 6 ? null : () => _addPhoto(o, i),
        ),
        reorderableRows(
          o.lines,
          onMove: (a, b) => setState(() => reorder(o.lines, a, b)),
          row: (j) => LineRow(o.lines[j], lead: o.lines.length > 1 ? dragGrip(j) : null, onTap: () => _editLine(o, j)),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _addLine(o),
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text('Add line'),
          ),
        ),
        const Divider(color: C.line),
        ...discountRows(q, o),
        if (q.taxPct > 0) sumRow('Tax (${fmtQty(q.taxPct)}%)', money(q.tax(o))),
        sumRow('Total', money(q.total(o)), bold: true),
        if (o.subtotal > 0)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _setTotal(o),
              icon: const Icon(Icons.handshake_outlined, size: 18),
              label: const Text('Set total'),
            ),
          ),
        if (q.hasDeposit && !q.isList) sumRow(q.depositLabel, money(q.deposit(o))),
      ]),
    );
  }
}

/// A saved quote: what the customer sees, plus send / approve / invoice.
class QuoteScreen extends StatefulWidget {
  final String id;
  const QuoteScreen({super.key, required this.id});
  @override
  State<QuoteScreen> createState() => _QuoteScreenState();
}

class _QuoteScreenState extends State<QuoteScreen> {
  Future<void> _send(Quote q, String how) async {
    final c = crm.customers[q.customerId];
    final org = team.orgId;
    if (c == null || org == null) return;
    // Do not disturb: nothing automatic goes to them; a send by hand asks first.
    if (c.paused &&
        !await confirm(context, 'Do not disturb is on',
            '${c.first.isEmpty ? 'This customer' : c.first} is paused: nothing automatic goes to them. Send this anyway?',
            yes: 'Send anyway')) {
      return;
    }
    if (!mounted) return;
    // The track color is picked (or skipped) before it goes out, so the shop
    // can order a color it doesn't have (Inventory > Reorder).
    if (!mounted) return;
    final link = q.linkFor(org);
    final company = team.orgName ?? 'Your Company';
    final hi = 'Hi ${c.first.isEmpty ? 'there' : c.first}';
    var words = '';
    if (how == 'text') {
      words = '$hi, here is your $company quote: $link';
      await openSms(c.telDigits, words);
    } else if (how == 'email') {
      final sent = await Navigator.of(context).push(MaterialPageRoute<bool>(
        builder: (_) => EmailComposeScreen(
          customer: c,
          subject: 'Your $company quote',
          body: '$hi,\n\nHere are your options. Pick the one you like and approve it right on the '
              'page:\n\n$link\n\nThanks,\n${team.me?.name ?? company}',
        ),
      ));
      if (sent != true) return;
    } else {
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) snack(ScaffoldMessenger.of(context), 'Link copied.');
    }
    await sales.markQuoteSent(q, how, body: words);
    if (mounted) await _askQualified(c);
  }

  /// After a quote goes out: was this a qualified lead? Marketing is paid
  /// on it, so a manager answers it while the visit is fresh. Asked until
  /// they say yes; nobody else can tick it (rules), so nobody else is asked.
  Future<void> _askQualified(Customer c) async {
    if (!team.isManager || c.qualified) return;
    final amountC = TextEditingController(text: '$kQualifiedDefault');
    final amount = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Qualified lead?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Was ${c.name.isEmpty ? 'this customer' : c.name} a qualified lead? Marketing is paid this amount for it.'),
          const SizedBox(height: 12),
          TextField(
            controller: amountC,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$ '),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Not qualified')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(amountC.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? kQualifiedDefault),
            child: const Text('Qualified'),
          ),
        ],
      ),
    );
    amountC.dispose();
    if (amount == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final err = await crm.setQualified(c, true, amount: amount);
    snack(m, err ?? 'Marked a qualified lead (\$$amount).');
  }


  Future<void> _approve(Quote q, int i) async {
    // Signed in person without a send: the track color is still asked here.
    if (!mounted) return;
    final nameC = TextEditingController(text: crm.customers[q.customerId]?.name ?? '');
    // Priced on a copy so ticking boxes never touches the live quote.
    final draft = q.copy()..picked = [];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
                title: Text('Approve ${q.options[i].name}?'),
                content: SingleChildScrollView(
                    child:
                        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (var a = 0; a < draft.addons.length; a++)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: draft.picked.contains(a),
                      title: Text(draft.addons[a].name),
                      subtitle: Text('+ ${money(draft.addons[a].total)}'),
                      onChanged: (v) => setD(() => v == true ? draft.picked.add(a) : draft.picked.remove(a)),
                    ),
                  Text(
                      '${money(draft.total(draft.options[i]))}'
                      '${q.hasDeposit ? ' · ${money(draft.deposit(draft.options[i]))} deposit' : ''}',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  const Text('Hand the phone to the customer to type their name.',
                      style: TextStyle(fontSize: 13, color: C.muted)),
                  const SizedBox(height: 6),
                  TextField(controller: nameC, decoration: const InputDecoration(labelText: 'Full name')),
                  const SizedBox(height: 12),
                  // FTC Cooling-Off Rule: this statement sits next to the signature.
                  const Text(
                    'You, the buyer, may cancel this transaction at any time prior to midnight of the third '
                    'business day after the date of this transaction. See the notice of cancellation form for an '
                    'explanation of this right.',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Tell the customer about this right out loud. The Notice of Cancellation is emailed to them '
                    'and shown on their quote link.',
                    style: TextStyle(fontSize: 12, color: C.muted),
                  ),
                ])),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Approve')),
                ],
              )),
    );
    final name = nameC.text.trim();
    nameC.dispose();
    if (ok != true || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final err = await sales.approveQuote(q, i, name, picked: draft.picked);
    final hasEmail = crm.customers[q.customerId]?.hasEmail ?? false;
    snack(
        m,
        err ??
            (hasEmail
                ? 'Approved. The customer is emailed their right-to-cancel notice and a deposit invoice to pay online.'
                : 'Approved. No email on file: give the customer two paper copies of the Notice of Cancellation, '
                    'or text them their quote link (it shows the notice).'));
  }

  /// A list quote: the customer ticks the options they keep and signs.
  Future<void> _approveList(Quote q) async {
    // Signed in person without a send: the track color is still asked here.
    if (!mounted) return;
    final nameC = TextEditingController(text: crm.customers[q.customerId]?.name ?? '');
    final keep = <int>{
      for (var i = 0; i < q.options.length; i++)
        if (q.options[i].lines.isNotEmpty) i
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final o = q.combined(keep);
        return AlertDialog(
          title: const Text('Which options are they keeping?'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var i = 0; i < q.options.length; i++)
                if (q.options[i].lines.isNotEmpty)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: keep.contains(i),
                    title: Text(q.options[i].name),
                    subtitle: Text(money(q.total(q.options[i]))),
                    onChanged: (v) => setD(() => v == true ? keep.add(i) : keep.remove(i)),
                  ),
              Text(
                  keep.isEmpty
                      ? 'Tick at least one.'
                      : '${money(q.total(o))}${q.hasDeposit ? ' · ${money(q.deposit(o))} deposit' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              const Text('Hand the phone to the customer to type their name.',
                  style: TextStyle(fontSize: 13, color: C.muted)),
              const SizedBox(height: 6),
              TextField(controller: nameC, decoration: const InputDecoration(labelText: 'Full name')),
              const SizedBox(height: 12),
              // FTC Cooling-Off Rule: this statement sits next to the signature.
              const Text(
                'You, the buyer, may cancel this transaction at any time prior to midnight of the third '
                'business day after the date of this transaction. See the notice of cancellation form for an '
                'explanation of this right.',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: keep.isEmpty ? null : () => Navigator.pop(ctx, true), child: const Text('Approve')),
          ],
        );
      }),
    );
    final name = nameC.text.trim();
    nameC.dispose();
    if (ok != true || !mounted || keep.isEmpty) return;
    final m = ScaffoldMessenger.of(context);
    final err = await sales.approveQuote(q, -1, name, kept: keep.toList());
    final hasEmail = crm.customers[q.customerId]?.hasEmail ?? false;
    snack(
        m,
        err ??
            (hasEmail
                ? 'Approved. The customer is emailed their copy and a deposit invoice to pay online.'
                : 'Approved. No email on file: give the customer two paper copies of the Notice of Cancellation, '
                    'or text them their quote link.'));
  }

  Future<void> _invoice(Quote q) async {
    // The customer chose "pay in full" on the deposit invoice: it already
    // covers the whole job, so there is no balance left to bill.
    final dep = sales.invoices['dep-${q.id}'];
    final paidUpFront = dep != null && dep.status != InvoiceStatus.void_ && dep.total >= q.total(q.chosenOption!);
    final billed = sales.billedOn(q.id);
    final kind = await showSheet<String>(
      context,
      (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            grabHandle(),
            if (paidUpFront)
              ListTile(
                leading: const Icon(Icons.check_circle_outline_rounded, color: Color(0xFF0A7C66)),
                title: const Text('Paid in full up front'),
                subtitle: Text('${dep.number} covers the whole job. Nothing is left to bill.'),
              )
            // The deposit invoice is made automatically on approval (dep-<quote>).
            else if (q.hasDeposit && !sales.invoices.containsKey('dep-${q.id}'))
              ListTile(
                title: const Text('Deposit invoice'),
                subtitle: Text(money(q.deposit(q.chosenOption!))),
                onTap: () => Navigator.pop(ctx, 'deposit'),
              ),
            if (!paidUpFront) ...[
              ListTile(
                title: Text(q.hasDeposit || billed != null ? 'Balance invoice' : 'Invoice'),
                subtitle: Text(billed == null
                    ? money(q.total(q.chosenOption!) - q.deposit(q.chosenOption!))
                    : '${money(max(0, q.total(q.chosenOption!) - billed))}  ·  after ${money(billed)} already paid or billed'),
                onTap: () => Navigator.pop(ctx, 'balance'),
              ),
              ListTile(
                title: const Text('Itemized invoice'),
                subtitle: Text(billed == null || billed <= 0
                    ? money(q.total(q.chosenOption!))
                    : 'Every line, less ${money(billed)} already paid or billed: '
                        '${money(max(0, q.total(q.chosenOption!) - billed))}'),
                onTap: () => Navigator.pop(ctx, 'itemized'),
              ),
            ],
          ])),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    final days = sales.settings.invoiceDueDays;
    final inv = kind == 'itemized'
        ? Invoice.itemized(q, dueDays: days, billed: billed)
        : Invoice.fromQuote(q, deposit: kind == 'deposit', dueDays: days, billed: kind == 'deposit' ? null : billed);
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final err = await sales.saveInvoice(inv);
    if (err != null) {
      snack(m, err);
      return;
    }
    nav.push(MaterialPageRoute<void>(builder: (_) => InvoiceScreen(id: inv.id)));
  }

  /// Schedule the install, or show when it is.
  Widget _installButton(Quote q) {
    return const SizedBox.shrink();
  }

  Future<void> _delete(Quote q) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Delete quote ${q.number}?'),
        content: const Text('The link stops working.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete', style: TextStyle(color: C.red))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final nav = Navigator.of(context);
    if (await sales.deleteQuote(q) == null) nav.pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([sales, jobs]),
        builder: (context, _) {
          final q = sales.quotes[widget.id];
          if (q == null) {
            return const Scaffold(
                body: SafeArea(child: Column(children: [PageBar('Quote'), EmptyState('This quote is gone.')])));
          }
          final c = crm.customers[q.customerId];
          final approved = q.status == QuoteStatus.approved;
          return Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: Column(children: [
                PageBar(
                  'Quote ${q.number}',
                  action: approved
                      ? null
                      : TextButton(
                          onPressed: () => Navigator.of(context)
                              .push(MaterialPageRoute<Quote>(builder: (_) => QuoteEditScreen(quote: q))),
                          child: const Text('Edit', style: TextStyle(fontSize: 17, color: C.blue)),
                        ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(q.customerName,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
                        _badge(q.status.label, q.status.color),
                      ]),
                      const SizedBox(height: 4),
                      Text(
                        [
                          'Created ${fmtDay(q.createdAt)}',
                          if (q.sentAt != null) 'sent ${fmtDay(q.sentAt!)}',
                          if (q.viewedAt != null)
                            'opened ${q.views == 1 ? 'once' : '${q.views} times'}, last ${fmtDay(q.viewedAt!)}'
                          else if (q.status == QuoteStatus.sent)
                            'not opened yet',
                          if (q.approvedAt != null) 'approved ${fmtDay(q.approvedAt!)}',
                          if (q.signedName.isNotEmpty) 'by ${q.signedName}',
                        ].join(' · '),
                        style: const TextStyle(fontSize: 13, color: C.muted),
                      ),
                      if (q.message.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(q.message, style: const TextStyle(fontSize: 15, color: C.ink2)),
                      ],
                      for (var i = 0; i < q.options.length; i++) _option(q, i),
                      if (q.isList && q.chosenOption != null) ...[
                        const SizedBox(height: 12),
                        ...discountRows(q, q.chosenOption!),
                        sumRow('They kept: ${q.chosenOption!.name}', money(q.total(q.chosenOption!)), bold: true),
                        if (q.hasDeposit) sumRow(q.depositLabel, money(q.deposit(q.chosenOption!))),
                      ],
                      if (q.isList && !approved && q.options.any((o) => o.lines.isNotEmpty)) ...[
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => _approveList(q),
                          style: FilledButton.styleFrom(backgroundColor: C.blue),
                          child: const Text('Customer approves'),
                        ),
                      ],
                      if (q.addons.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Text(approved ? 'Add-ons' : 'Optional add-ons',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        for (var a = 0; a < q.addons.length; a++)
                          if (!approved || q.picked.contains(a))
                            Row(children: [
                              if (approved)
                                const Padding(
                                  padding: EdgeInsets.only(right: 8),
                                  child: Icon(Icons.check_circle_rounded, size: 18, color: Color(0xFF0A7C66)),
                                ),
                              Expanded(child: LineRow(q.addons[a])),
                            ]),
                        if (approved && q.picked.isEmpty) const Text('None picked.', style: TextStyle(color: C.muted)),
                      ],
                      const SizedBox(height: 18),
                      const SizedBox(height: 8),
                      if (approved) ...[
                        PrimaryButton('Create invoice', onTap: () => _invoice(q)),
                        const SizedBox(height: 8),
                        _installButton(q),
                      ] else ...[
                        const Text('Send', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (c?.telDigits ?? '').isEmpty ? null : () => _send(q, 'text'),
                              icon: const Icon(Icons.sms_outlined),
                              label: const Text('Text'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (c?.hasEmail ?? false) ? () => _send(q, 'email') : null,
                              icon: const Icon(Icons.mail_outline_rounded),
                              label: const Text('Email'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _send(q, 'copy'),
                              icon: const Icon(Icons.link_rounded),
                              label: const Text('Link'),
                            ),
                          ),
                        ]),
                        if (q.status != QuoteStatus.declined)
                          Center(
                            child: TextButton(
                              onPressed: () => sales.declineQuote(q),
                              child: const Text('Mark declined', style: TextStyle(color: C.ink2)),
                            ),
                          ),
                      ],
                      // What the customer sees, without counting as their open.
                      Center(
                        child: TextButton.icon(
                          onPressed: team.orgId == null
                              ? null
                              : () => launchUrl(Uri.parse('${q.linkFor(team.orgId!)}&preview=1'),
                                  mode: LaunchMode.externalApplication),
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('Preview as customer'),
                        ),
                      ),
                      Center(
                        child: TextButton.icon(
                          onPressed: () => saveQuoteTemplate(context, q),
                          icon: const Icon(Icons.bookmark_add_outlined),
                          label: const Text('Save as template'),
                        ),
                      ),
                      Center(
                        child: TextButton.icon(
                          onPressed: () => _delete(q),
                          icon: const Icon(Icons.delete_outline_rounded, color: C.red),
                          label: const Text('Delete quote', style: TextStyle(color: C.red)),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      );

  Widget _option(Quote q, int i) {
    final o = q.options[i];
    final picked = q.isList ? q.kept.contains(i) : q.chosen == i;
    final approved = q.status == QuoteStatus.approved;
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        border: Border.all(color: picked ? QuoteStatus.approved.color : C.line, width: picked ? 2 : 1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(o.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          if (picked) _badge(q.isList ? 'Kept' : 'Chosen', QuoteStatus.approved.color),
        ]),
        if (o.note.isNotEmpty) Text(o.note, style: const TextStyle(fontSize: 13, color: C.ink2)),
        PhotoStrip(urls: o.photos),
        for (final l in o.lines) LineRow(l),
        const Divider(color: C.line),
        ...discountRows(q, o),
        if (q.taxPct > 0) sumRow('Tax (${fmtQty(q.taxPct)}%)', money(q.tax(o))),
        sumRow('Total', money(q.total(o)), bold: true),
        if (q.hasDeposit && !q.isList) sumRow(q.depositLabel, money(q.deposit(o))),
        if (!approved && !q.isList && o.lines.isNotEmpty) ...[
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () => _approve(q, i),
            style: FilledButton.styleFrom(backgroundColor: C.blue),
            child: const Text('Customer approves this one'),
          ),
        ],
      ]),
    );
  }
}

/// The price and the discount, when [o] has one, as the customer sees them.
List<Widget> discountRows(Quote q, QuoteOption o) {
  final off = q.discountOf(o);
  if (off <= 0) return const [];
  return [
    sumRow('Price', money(o.subtotal)),
    sumRow(q.hasQuoteDiscount ? q.discountName : 'Discount', '−${money(off)}'),
  ];
}

/// Every option of a list quote together, with the quote's flat discount.
List<Widget> allTogether(Quote q) {
  final all = q.combined(List.generate(q.options.length, (i) => i));
  return [
    if (q.discountAmount > 0) ...discountRows(q, all),
    sumRow('All options together', money(q.total(all))),
  ];
}

/// Saves [q]'s options and add-ons as a template new quotes can start from.
/// Works on any quote, approved ones included.
Future<void> saveQuoteTemplate(BuildContext context, Quote q) async {
  final m = ScaffoldMessenger.of(context);
  final nameC = TextEditingController(text: q.options.isEmpty ? '' : q.options.first.name);
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Save as template'),
      content: TextField(
        controller: nameC,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'e.g. Front + garage package'),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, nameC.text), child: const Text('Save')),
      ],
    ),
  );
  nameC.dispose();
  final n = name?.trim() ?? '';
  if (n.isEmpty) return;
  final err = await sales.saveTemplate(QuoteTemplate.of(q, n.length > 80 ? n.substring(0, 80) : n));
  snack(m, err ?? 'Saved "$n". New quotes can start from it.');
}

Widget _badge(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
    );

Widget statusBadge(String text, Color color) => _badge(text, color);
