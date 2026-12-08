import 'package:flutter/material.dart';

import '../theme.dart';
import 'line_editor.dart' show dragGrip;

/// Desktop pieces for the web CRM (QuoteIQ-style): a page header with a
/// toolbar, and a sortable table that fills the width.

/// At or above this width the CRM lists render as tables.
bool isDesk(BuildContext context) => MediaQuery.sizeOf(context).width >= 900;

const deskBg = Color(0xFFF6F7F9);

/// Title row plus a toolbar: search on the left, buttons on the right.
class DeskHeader extends StatelessWidget {
  final String title, subtitle;
  final Widget? search;
  final List<Widget> actions;
  const DeskHeader({super.key, required this.title, this.subtitle = '', this.search, this.actions = const []});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            // Opened from Account or Business settings rather than the sidebar.
            if (Navigator.canPop(context)) ...[
              IconButton(
                tooltip: 'Back',
                onPressed: () => Navigator.maybePop(context),
                icon: const Icon(Icons.arrow_back_rounded),
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 4),
            ],
            Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, color: C.ink2, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 14),
          // Search and buttons share a row when there is room; otherwise the
          // buttons wrap underneath.
          LayoutBuilder(builder: (context, box) {
            final room = box.maxWidth - 150.0 * actions.length >= 360;
            final buttons = Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.end,
              children: actions,
            );
            // No search box: buttons sit at the right edge.
            if (search == null) return Align(alignment: Alignment.centerRight, child: buttons);
            if (room) {
              return Row(children: [
                if (search != null) Expanded(child: search!) else const Spacer(),
                const SizedBox(width: 10),
                // Bounded, so a group wider than expected wraps instead of overflowing.
                Flexible(child: buttons),
              ]);
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (search != null) ...[search!, const SizedBox(height: 10)],
              Align(alignment: Alignment.centerRight, child: buttons),
            ]);
          }),
        ]),
      );
}

class DeskSearch extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  const DeskSearch({super.key, required this.controller, required this.hint, required this.onChanged});

  @override
  Widget build(BuildContext context) => Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: C.line),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(children: [
          SearchClearIcon(controller: controller, onChanged: onChanged, size: 20, color: C.ink2),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: const TextStyle(fontSize: 15),
              decoration: bare(hint),
            ),
          ),
        ]),
      );
}

/// White outlined toolbar button; [primary] makes it the filled one.
class DeskButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;
  const DeskButton(this.label, this.icon, {super.key, this.onPressed, this.primary = false});

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 42)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
      textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
    );
    return primary
        ? FilledButton.icon(
            onPressed: onPressed,
            style: style.copyWith(backgroundColor: const WidgetStatePropertyAll(C.blue)),
            icon: Icon(icon, size: 18),
            label: Text(label),
          )
        : OutlinedButton.icon(
            onPressed: onPressed,
            style: style.copyWith(
              foregroundColor: const WidgetStatePropertyAll(C.ink),
              backgroundColor: const WidgetStatePropertyAll(Colors.white),
              side: const WidgetStatePropertyAll(BorderSide(color: C.line)),
            ),
            icon: Icon(icon, size: 18, color: C.ink2),
            label: Text(label),
          );
  }
}

/// A colored label: stage, quote status, invoice status.
class StatusPill extends StatelessWidget {
  final String label;
  final Color color;
  const StatusPill(this.label, this.color, {super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
        child: Text(label, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w700)),
      );
}

class DeskCol<T> {
  final String label;
  final int flex;
  final Widget Function(T) cell;

  /// Null = not sortable.
  final Comparable<dynamic> Function(T)? sortBy;
  final bool alignEnd;
  const DeskCol(this.label, this.cell, {this.flex = 2, this.sortBy, this.alignEnd = false});
}

/// Text cell that ellipsizes.
Widget cellText(String s, {bool bold = false, Color color = C.ink}) => Text(
      s.isEmpty ? '-' : s,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: 14, color: s.isEmpty ? C.muted : color, fontWeight: bold ? FontWeight.w600 : FontWeight.w400),
    );

/// Sortable, paged table in a white card. Click a header to sort; click a
/// row to open it. With [onReorder], rows drag into a new order by their
/// grips while no column sorts them (a third click on a header unsorts).
class DeskTable<T> extends StatefulWidget {
  final List<DeskCol<T>> cols;
  final List<T> rows;
  final void Function(T) onTap;
  final String empty;
  final int initialSort;
  final bool initialAsc;

  /// Indexes into [rows], as onReorderItem reports them (see reorder).
  final void Function(int from, int to)? onReorder;
  const DeskTable({
    super.key,
    required this.cols,
    required this.rows,
    required this.onTap,
    this.empty = 'Nothing here yet.',
    this.initialSort = -1,
    this.initialAsc = true,
    this.onReorder,
  });

  @override
  State<DeskTable<T>> createState() => _DeskTableState<T>();
}

class _DeskTableState<T> extends State<DeskTable<T>> {
  late int sort = widget.initialSort;
  late bool asc = widget.initialAsc;
  int page = 0, perPage = 25;

  @override
  Widget build(BuildContext context) {
    final rows = [...widget.rows];
    final by = sort >= 0 ? widget.cols[sort].sortBy : null;
    if (by != null) {
      rows.sort((a, b) {
        final r = by(a).compareTo(by(b));
        return asc ? r : -r;
      });
    }
    final pages = (rows.length / perPage).ceil().clamp(1, 1 << 30);
    if (page >= pages) page = pages - 1;
    final shown = rows.skip(page * perPage).take(perPage).toList();
    final drag = widget.onReorder != null && sort < 0 && rows.length > 1;
    Widget row(int i) => InkWell(
          onTap: () => widget.onTap(shown[i]),
          hoverColor: const Color(0xFFF3F6FF),
          child: Padding(
            padding: EdgeInsets.fromLTRB(drag ? 8 : 18, 13, 18, 13),
            child: Row(children: [
              if (drag) dragGrip(i),
              for (final c in widget.cols)
                Expanded(
                  flex: c.flex,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Align(
                      alignment: c.alignEnd ? Alignment.centerRight : Alignment.centerLeft,
                      child: c.cell(shown[i]),
                    ),
                  ),
                ),
            ]),
          ),
        );

    return Container(
      margin: const EdgeInsets.fromLTRB(28, 0, 28, 24),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: C.line),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Container(
          color: const Color(0xFFFAFBFC),
          padding: EdgeInsets.fromLTRB(drag ? 36 : 18, 12, 18, 12),
          child: Row(children: [
            for (var i = 0; i < widget.cols.length; i++) Expanded(flex: widget.cols[i].flex, child: _head(i)),
          ]),
        ),
        const Divider(height: 1, color: C.line),
        Expanded(
          child: shown.isEmpty
              ? Center(child: Text(widget.empty, style: const TextStyle(color: C.ink2)))
              : drag
                  ? ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: shown.length,
                      onReorderItem: (a, b) => widget.onReorder!(page * perPage + a, page * perPage + b),
                      itemBuilder: (_, i) => DecoratedBox(
                        key: ObjectKey(shown[i]),
                        decoration:
                            const BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: C.line))),
                        child: row(i),
                      ),
                    )
                  : ListView.separated(
                      itemCount: shown.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                      itemBuilder: (_, i) => row(i),
                    ),
        ),
        const Divider(height: 1, color: C.line),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            const Text('Rows per page', style: TextStyle(fontSize: 13, color: C.ink2)),
            const SizedBox(width: 8),
            DropdownButton<int>(
              value: perPage,
              underline: const SizedBox(),
              style: const TextStyle(fontSize: 13, color: C.ink),
              items: [
                for (final n in const [25, 50, 100]) DropdownMenuItem(value: n, child: Text('$n'))
              ],
              onChanged: (n) => setState(() {
                perPage = n ?? 25;
                page = 0;
              }),
            ),
            const SizedBox(width: 20),
            Text(
              rows.isEmpty ? '0 of 0' : '${page * perPage + 1}-${page * perPage + shown.length} of ${rows.length}',
              style: const TextStyle(fontSize: 13, color: C.ink2),
            ),
            IconButton(
              onPressed: page > 0 ? () => setState(() => page--) : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            IconButton(
              onPressed: page < pages - 1 ? () => setState(() => page++) : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _head(int i) {
    final c = widget.cols[i];
    final label = Text(c.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.ink2));
    if (c.sortBy == null) {
      return Align(alignment: c.alignEnd ? Alignment.centerRight : Alignment.centerLeft, child: label);
    }
    return Align(
      alignment: c.alignEnd ? Alignment.centerRight : Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => setState(() {
          if (sort == i && !asc && widget.onReorder != null) {
            sort = -1; // back to the dragged order
            asc = true;
          } else if (sort == i) {
            asc = !asc;
          } else {
            sort = i;
            asc = true;
          }
        }),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          label,
          const SizedBox(width: 4),
          Icon(
            sort != i ? Icons.unfold_more_rounded : (asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded),
            size: 15,
            color: sort == i ? C.blue : C.muted,
          ),
        ]),
      ),
    );
  }
}
