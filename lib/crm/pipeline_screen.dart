import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth.dart';
import '../models.dart';
import '../theme.dart';
import 'book_appt.dart';
import 'card_status.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart';
import 'desk.dart';
import 'invoice.dart';
import 'quote.dart';
import 'sales.dart';

/// Every customer as a card in a column per stage. Drag a card to move it;
/// click it to open the customer. Column headers carry the count and, for
/// people who see prices, the quoted value.
class PipelineScreen extends StatefulWidget {
  final void Function(House)? onOpenHouse;
  const PipelineScreen({super.key, this.onOpenHouse});
  @override
  State<PipelineScreen> createState() => _PipelineScreenState();
}

class _PipelineScreenState extends State<PipelineScreen> {
  String q = '';
  bool mine = false, dueOnly = false, showLost = false, showArchived = false;
  final searchC = TextEditingController();

  /// The board slides sideways with the bar along the bottom.
  final board = ScrollController();

  /// How big the board is drawn: smaller fits more columns on screen.
  /// Kept on this device.
  double zoom = 1;
  static const _zoomKey = 'pipelineZoom', _minZoom = 0.5, _maxZoom = 1.5;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final z = p.getDouble(_zoomKey);
      if (z != null && mounted) setState(() => zoom = z.clamp(_minZoom, _maxZoom));
    });
  }

  @override
  void dispose() {
    searchC.dispose();
    board.dispose();
    super.dispose();
  }

  void _zoomTo(double z) {
    final v = (z.clamp(_minZoom, _maxZoom) * 10).round() / 10;
    if (v == zoom) return;
    setState(() => zoom = v);
    SharedPreferences.getInstance().then((p) => p.setDouble(_zoomKey, v));
  }

  Widget _zoomControls() => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: C.line),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: 'Zoom out',
            visualDensity: VisualDensity.compact,
            onPressed: zoom > _minZoom ? () => _zoomTo(zoom - 0.1) : null,
            icon: const Icon(Icons.zoom_out_rounded, size: 20),
          ),
          InkWell(
            onTap: () => _zoomTo(1),
            child: Tooltip(
              message: 'Back to 100%',
              child: SizedBox(
                width: 44,
                child: Text('${(zoom * 100).round()}%',
                    textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Zoom in',
            visualDensity: VisualDensity.compact,
            onPressed: zoom < _maxZoom ? () => _zoomTo(zoom + 0.1) : null,
            icon: const Icon(Icons.zoom_in_rounded, size: 20),
          ),
        ]),
      );

  /// The columns, drawn at [zoom] and slid with the bar along the bottom.
  Widget _board(List<Widget> columns) => LayoutBuilder(builder: (context, box) {
        // Lay out at the unzoomed size, then scale to fill the space.
        final w = box.maxWidth / zoom, h = (box.maxHeight - 22) / zoom;
        return Scrollbar(
          controller: board,
          thumbVisibility: true,
          trackVisibility: true,
          interactive: true,
          thickness: 14,
          radius: const Radius.circular(7),
          child: Padding(
            // Room under the columns for the bar.
            padding: const EdgeInsets.only(bottom: 22),
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: w,
                maxWidth: w,
                minHeight: h,
                maxHeight: h,
                child: Transform.scale(
                  scale: zoom,
                  alignment: Alignment.topLeft,
                  // The bar below is the board's only scrollbar.
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                    child: ListView(
                      controller: board,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(28, 0, 28, 8),
                      children: columns,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      });

  /// What the customer is worth right now: the approved quote, else the
  /// dearest option of their latest open quote.
  Map<String, int> _values() {
    final out = <String, int>{};
    if (!sales.allowed) return out;
    for (final x in sales.quotes.values) {
      if (x.status == QuoteStatus.declined || x.options.isEmpty) continue;
      final v = x.chosenOption != null ? x.total(x.chosenOption!) : x.range.$2;
      final have = out[x.customerId];
      if (x.status == QuoteStatus.approved || have == null || v > have) out[x.customerId] = v;
    }
    return out;
  }

  /// Each customer's status pill. Quotes and invoices only for people who
  /// see prices; everyone sees an upcoming appointment.
  Map<String, (String, Color)> _statuses(Iterable<Customer> list) {
    final qs = <String, List<Quote>>{};
    final inv = <String, List<Invoice>>{};
    if (sales.allowed) {
      for (final x in sales.quotes.values) {
        (qs[x.customerId] ??= []).add(x);
      }
      for (final x in sales.invoices.values) {
        (inv[x.customerId] ??= []).add(x);
      }
    }
    return {
      for (final c in list)
        if (cardStatus(
                quotes: qs[c.id] ?? const [], invoices: inv[c.id] ?? const [], apptAt: c.apptAt, clearing: sales.clearingOn)
            case final st?)
          c.id: st,
    };
  }

  bool _keep(Customer c) {
    if (mine && c.ownerId != Auth.instance.user?.uid) return false;
    if (dueOnly && (c.followUpAt == null || c.followUpAt!.isAfter(DateTime.now()))) return false;
    if (q.isEmpty) return true;
    return '${c.name} ${c.phone} ${c.email} ${c.fullAddress} ${c.tags.join(' ')}'.toLowerCase().contains(q.toLowerCase());
  }

  void _open(Customer c) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => CustomerScreen(id: c.id, onOpenHouse: widget.onOpenHouse),
      ));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([crm, sales]),
        builder: (context, _) {
          final values = _values();
          final now = DateTime.now();
          final kept = crm.all.where(_keep).toList();
          final archived = kept.where((c) => c.archived(now)).length;
          final list = showArchived ? kept : kept.where((c) => !c.archived(now)).toList();
          final status = _statuses(list);
          final due = crm.all.where((c) => c.followUpAt != null && !c.followUpAt!.isAfter(DateTime.now())).length;
          // Backburner after Installed; Lost last, when shown.
          final stages = [
            for (final s in Stage.values)
              if (s != Stage.lost) s,
            if (showLost) Stage.lost,
          ];
          return Material(
            color: deskBg,
            child: Column(children: [
              DeskHeader(
                title: 'Pipeline',
                subtitle: 'Drag a card to change its stage',
                search: DeskSearch(
                  controller: searchC,
                  hint: 'Filter by name, phone, address or tag',
                  onChanged: (v) => setState(() => q = v.trim()),
                ),
                actions: [
                  _zoomControls(),
                  _toggle('Mine', mine, (v) => setState(() => mine = v)),
                  _toggle(due == 0 ? 'Follow-ups due' : 'Follow-ups due ($due)', dueOnly, (v) => setState(() => dueOnly = v)),
                  _toggle('Show lost', showLost, (v) => setState(() => showLost = v)),
                  Tooltip(
                    message: 'Sold and Installed customers leave the board 2 months after the sale',
                    child: _toggle(archived == 0 ? 'Show archived' : 'Show archived ($archived)', showArchived,
                        (v) => setState(() => showArchived = v)),
                  ),
                ],
              ),
              Expanded(
                child: !crm.ready
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                    : _board([
                        for (final s in stages)
                          _column(
                              s,
                              list.where((c) => c.stage == s).toList()
                                ..sort((a, b) => (a.followUpAt ?? DateTime(9999)).compareTo(b.followUpAt ?? DateTime(9999))),
                              values,
                              status),
                      ]),
              ),
            ]),
          );
        },
      );

  Widget _toggle(String label, bool on, ValueChanged<bool> onChanged) => FilterChip(
        label: Text(label),
        selected: on,
        onSelected: onChanged,
        showCheckmark: false,
        selectedColor: C.blue2,
        side: BorderSide(color: on ? C.blue : C.line),
        labelStyle: TextStyle(fontWeight: FontWeight.w700, color: on ? C.blue : C.ink),
        backgroundColor: Colors.white,
      );

  Widget _column(Stage s, List<Customer> cards, Map<String, int> values, Map<String, (String, Color)> status) {
    final worth = cards.fold(0, (t, c) => t + (values[c.id] ?? 0));
    return DragTarget<Customer>(
      onWillAcceptWithDetails: (d) => d.data.stage != s,
      // Any card to any column, any time. Appointment offers to book a time
      // (so it lands on the calendar) but never insists.
      onAcceptWithDetails: (d) async {
        final c = d.data;
        final m = ScaffoldMessenger.of(context);
        final err = await crm.setStage(c, s);
        if (err != null) {
          m.showSnackBar(SnackBar(content: Text('${c.name} was not moved. $err')));
          return;
        }
        if (s == Stage.appointment && (c.apptAt == null || c.apptAt!.isBefore(DateTime.now()))) {
          m.showSnackBar(SnackBar(persist: false, showCloseIcon: true, 
            content: Text('${c.name} moved to Appointment.'),
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
                label: 'Book a time',
                onPressed: () {
                  if (mounted) bookForCustomer(context, c);
                }),
          ));
        }
      },
      builder: (context, hovering, _) => Container(
        width: 272,
        margin: const EdgeInsets.only(right: 14),
        decoration: BoxDecoration(
          color: hovering.isNotEmpty ? s.color.withValues(alpha: 0.08) : const Color(0xFFEFF1F4),
          border: Border.all(color: hovering.isNotEmpty ? s.color : Colors.transparent, width: 2),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Row(children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: s.color, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text(s.label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(width: 6),
              Text('${cards.length}', style: const TextStyle(fontSize: 13, color: C.ink2, fontWeight: FontWeight.w700)),
              const Spacer(),
              if (worth > 0) Text(money(worth), style: const TextStyle(fontSize: 13, color: C.ink2, fontWeight: FontWeight.w700)),
            ]),
          ),
          Expanded(
            child: cards.isEmpty
                ? const Center(child: Text('Drop here', style: TextStyle(color: C.muted)))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    itemCount: cards.length,
                    itemBuilder: (_, i) {
                      final c = cards[i];
                      final card = _card(c, values[c.id], status[c.id]);
                      return Draggable<Customer>(
                        data: c,
                        feedback: Material(
                          color: Colors.transparent,
                          child: SizedBox(width: 252, child: Opacity(opacity: 0.9, child: card)),
                        ),
                        childWhenDragging: Opacity(opacity: 0.3, child: card),
                        child: card,
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _card(Customer c, int? value, (String, Color)? status) {
    final f = c.followUpAt;
    final late = f != null && f.isBefore(DateTime.now());
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _open(c),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: cellText(c.name, bold: true)),
                if (value != null && value > 0)
                  Text(money(value), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              ]),
              if (c.city.isNotEmpty || c.address.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: cellText(c.city.isNotEmpty ? c.city : c.address, color: C.ink2),
                ),
              if (status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: StatusPill(status.$1, status.$2),
                ),
              if (f != null || c.nextStep.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Icon(Icons.alarm_rounded, size: 14, color: late ? C.red : const Color(0xFFF59E0B)),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        [if (f != null) DateFormat('MMM d').format(f), if (c.nextStep.isNotEmpty) c.nextStep].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: late ? C.red : C.ink2, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ]),
                ),
              if (c.tags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(c.tags.join(' · '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: C.muted)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
