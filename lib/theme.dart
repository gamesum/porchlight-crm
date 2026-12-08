import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class C {
  static const blue = Color(0xFF0B5CFF);
  static const blue2 = Color(0xFFE8F0FF);
  static const ink = Color(0xFF1F2733);
  static const ink2 = Color(0xFF4B5563);
  static const muted = Color(0xFF8A94A3);
  static const line = Color(0xFFE6E8EC);
  static const field = Color(0xFFF3F4F6);
  static const green = Color(0xFF7CC242);
  /// Green text and icons on white (readable); [green2] its pale fill.
  static const greenInk = Color(0xFF3F7D14);
  static const green2 = Color(0xFFEAF6DF);
  static const red = Color(0xFFEF4444);
  static const label = Color(0xFF4A4F57);
}

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: C.blue, primary: C.blue, surface: Colors.white),
    scaffoldBackgroundColor: Colors.white,
    appBarTheme: const AppBarTheme(scrolledUnderElevation: 0, surfaceTintColor: Colors.transparent, backgroundColor: Colors.white),
  );
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: const BorderSide(color: Color(0xFFBFC4CC)),
  );
  return base.copyWith(
    textTheme: GoogleFonts.interTextTheme(base.textTheme).apply(bodyColor: C.ink, displayColor: C.ink),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.white,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: C.ink,
      actionTextColor: const Color(0xFF8FB4FF),
      contentTextStyle: GoogleFonts.inter(color: Colors.white, fontSize: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      hintStyle: const TextStyle(color: C.muted),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: C.blue, width: 1.6)),
    ),
  );
}

/// Decoration for a text field that sits inside its own card or pill.
/// `InputDecoration.collapsed` still inherits the global filled/outlined
/// theme, which drew a grey box inside the search card - this opts out.
InputDecoration bare(String hint) => InputDecoration(
      hintText: hint,
      isCollapsed: true,
      filled: false,
      fillColor: Colors.transparent,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      disabledBorder: InputBorder.none,
      contentPadding: EdgeInsets.zero,
    );

/// The left icon of a search box: a magnifier while it is empty, an X while
/// it has text. Tapping the X clears the box and reports '' (2026-12-04).
class SearchClearIcon extends StatelessWidget {
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final double size;
  final Color? color;
  const SearchClearIcon({super.key, required this.controller, this.onChanged, this.size = 22, this.color});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, v, _) => v.text.isEmpty
            ? Icon(Icons.search_rounded, size: size, color: color)
            : Tooltip(
                message: 'Clear',
                child: InkResponse(
                  radius: size,
                  onTap: () {
                    controller.clear();
                    onChanged?.call('');
                  },
                  child: Icon(Icons.close_rounded, size: size, color: color),
                ),
              ),
      );
}

/// A TextField for searching, with [SearchClearIcon] on the left.
class SearchField extends StatefulWidget {
  final TextEditingController? controller;
  final InputDecoration decoration;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final TextInputAction? textInputAction;
  final TextStyle? style;
  final double iconSize;
  const SearchField({
    super.key,
    this.controller,
    this.decoration = const InputDecoration(),
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.textInputAction,
    this.style,
    this.iconSize = 24,
  });

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  TextEditingController? _own;
  TextEditingController get _c => widget.controller ?? (_own ??= TextEditingController());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        autofocus: widget.autofocus,
        textInputAction: widget.textInputAction,
        style: widget.style,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        decoration: widget.decoration.copyWith(
          prefixIcon: SearchClearIcon(controller: _c, onChanged: widget.onChanged, size: widget.iconSize),
        ),
      );
}

/// Round status marker with a house glyph, used in lists and the sheet header.
class DotPin extends StatelessWidget {
  final Color color;
  final double size;
  const DotPin({super.key, required this.color, this.size = 34});
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(Icons.home_rounded, color: Colors.white, size: size * 0.55),
      );
}

class PrimaryButton extends StatelessWidget {
  final String label;

  /// Null disables the button - used while a sign-in request is in flight.
  final VoidCallback? onTap;
  const PrimaryButton(this.label, {super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: onTap,
          style: FilledButton.styleFrom(
            backgroundColor: C.blue,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          child: Text(label),
        ),
      );
}

class FieldLabel extends StatelessWidget {
  final String text;
  final double top;
  const FieldLabel(this.text, {super.key, this.top = 16});
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: top, bottom: 8),
        child: Text(text, style: const TextStyle(fontSize: 15, color: C.label, fontWeight: FontWeight.w500)),
      );
}

/// iOS-style segmented control, like the Home range picker.
class Seg extends StatelessWidget {
  final List<String> options;
  final int? selected;
  final ValueChanged<int> onTap;
  const Seg({super.key, required this.options, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          for (var i = 0; i < options.length; i++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTap(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected == i ? Colors.white : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: selected == i
                        ? const [BoxShadow(color: Color(0x1F101828), blurRadius: 3, offset: Offset(0, 1))]
                        : null,
                  ),
                  child: Text(options[i],
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: selected == i ? C.ink : C.ink2)),
                ),
              ),
            ),
        ]),
      );
}

class PillChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const PillChip(this.label, {super.key, this.on = false, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            color: on ? C.blue : Colors.white,
            border: Border.all(color: on ? C.blue : C.line),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(label,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: on ? Colors.white : C.ink)),
        ),
      );
}

class EmptyState extends StatelessWidget {
  final String text;
  const EmptyState(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: C.blue2, shape: BoxShape.circle),
            child: const Icon(Icons.home_rounded, color: C.blue, size: 30),
          ),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 15)),
        ]),
      );
}

class NavBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;

  /// Unread count for the Inbox tab (Tabs.inbox, 13), or null for no Inbox:
  /// setters do not text from the company number.
  final int? inbox;

  /// Other tabs instead of the field ones (tab index, icon, label). The
  /// installer and bookkeeper apps use this.
  final List<(int, IconData, String)>? items;

  /// Team chats with something new (Tabs.chat, 18).
  final int chat;

  /// Counts for any other tab, by tab index (training to do, low stock).
  final Map<int, int> badges;
  const NavBar({super.key, required this.index, required this.onTap, this.inbox, this.items, this.chat = 0, this.badges = const {}});

  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: C.line)),
        ),
        child: SafeArea(
          top: false,
          child: Row(children: items != null ? [for (final (i, ic, l) in items!) _item(i, ic, l, badge: i == 18 ? chat : (i == 13 ? inbox ?? 0 : badges[i] ?? 0))] : [
            _item(0, Icons.home_outlined, 'Home'),
            _item(1, Icons.location_on_outlined, 'Map'),
            _item(2, Icons.calendar_month_outlined, 'Calendar'),
            _item(3, Icons.people_alt_outlined, 'Customers'),
            if (inbox != null) _item(13, Icons.forum_outlined, 'Inbox', badge: inbox!),
            _item(18, Icons.question_answer_outlined, 'Chat', badge: chat),
            _item(4, Icons.account_circle_outlined, 'Account'),
          ]),
        ),
      );

  Widget _item(int i, IconData icon, String label, {int badge = 0}) {
    final on = i == index;
    final ico = Icon(icon, size: 26, color: on ? C.blue : const Color(0xFF3D4B5F));
    return Expanded(
      child: InkWell(
        onTap: () => onTap(i),
        child: Stack(alignment: Alignment.topCenter, children: [
          if (on) Container(width: 28, height: 4, color: C.green),
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              badge > 0 ? Badge(label: Text(badge > 99 ? '99+' : '$badge'), child: ico) : ico,
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: C.ink2)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The NavBar's tabs as a rail, for wide screens (the web app on a computer).
class SideNav extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const SideNav({super.key, required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) => NavigationRail(
        selectedIndex: index,
        onDestinationSelected: onTap,
        labelType: NavigationRailLabelType.all,
        backgroundColor: Colors.white,
        indicatorColor: C.blue2,
        selectedIconTheme: const IconThemeData(color: C.blue),
        unselectedIconTheme: const IconThemeData(color: Color(0xFF3D4B5F)),
        selectedLabelTextStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.ink),
        unselectedLabelTextStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: C.ink2),
        leading: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Image.asset('assets/brand/porchlight_mark.png', width: 36, errorBuilder: (_, __, ___) => const SizedBox()),
        ),
        destinations: const [
          NavigationRailDestination(icon: Icon(Icons.home_outlined), label: Text('Home')),
          NavigationRailDestination(icon: Icon(Icons.location_on_outlined), label: Text('Map')),
          NavigationRailDestination(icon: Icon(Icons.calendar_month_outlined), label: Text('Calendar')),
          NavigationRailDestination(icon: Icon(Icons.people_alt_outlined), label: Text('Customers')),
          NavigationRailDestination(icon: Icon(Icons.account_circle_outlined), label: Text('Account')),
        ],
      );
}

/// A person's round picture, falling back to their initial when there is no
/// photo or it fails to load (no signal).
class Avatar extends StatelessWidget {
  final String name, url;
  final double size;
  final Color bg, fg;
  const Avatar({
    super.key,
    required this.name,
    this.url = '',
    this.size = 40,
    this.bg = C.blue2,
    this.fg = C.blue,
  });

  @override
  Widget build(BuildContext context) => CircleAvatar(
        radius: size / 2,
        backgroundColor: bg,
        // Decoded at the size it is drawn, not the full upload.
        foregroundImage: url.isEmpty ? null : ResizeImage(NetworkImage(url), width: (size * 3).round()),
        onForegroundImageError: url.isEmpty ? null : (_, __) {},
        child: Text(
          (name.trim().isEmpty ? '?' : name.trim().characters.first).toUpperCase(),
          style: TextStyle(fontWeight: FontWeight.w800, color: fg, fontSize: size * 0.4),
        ),
      );
}

/// Grey drag handle at the top of a bottom sheet.
Widget grabHandle() => Center(
      child: Container(
        width: 40,
        height: 5,
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(color: const Color(0xFFD5D9DF), borderRadius: BorderRadius.circular(9)),
      ),
    );

/// Standard white bottom sheet with the rounded top the rest of the app uses.
Future<T?> showSheet<T>(BuildContext context, Widget Function(BuildContext) builder) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88),
      builder: (ctx) => DragToClose(
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: builder(ctx),
        ),
      ),
    );

/// showModalBottomSheet with pull-down-to-close for scrolling content. Same
/// parameters as the ones the app uses; swap it in anywhere.
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  Color? barrierColor,
  ShapeBorder? shape,
  BoxConstraints? constraints,
}) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: isScrollControlled,
      barrierColor: barrierColor,
      shape: shape,
      constraints: constraints,
      builder: (ctx) => DragToClose(child: builder(ctx)),
    );

/// Lets a bottom sheet whose content scrolls be pulled down to close.
///
/// A sheet drags closed on its own only while nothing inside it wants the
/// gesture. Once the content is taller than the sheet, the scroll view takes
/// every vertical drag and the sheet can only be closed by tapping outside.
/// This watches for a downward pull while the content is already at the top
/// (Android's overscroll, iOS's bounce) and closes the sheet.
class DragToClose extends StatefulWidget {
  final Widget child;
  const DragToClose({super.key, required this.child});
  @override
  State<DragToClose> createState() => _DragToCloseState();
}

class _DragToCloseState extends State<DragToClose> {
  static const _threshold = 70.0;
  double _pull = 0;
  bool _closing = false;

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical || _closing) return false;
    final atTop = n.metrics.pixels <= n.metrics.minScrollExtent;
    if (n is ScrollStartNotification) {
      _pull = 0;
    } else if (n is OverscrollNotification && n.dragDetails != null && n.overscroll < 0 && atTop) {
      _pull -= n.overscroll; // clamping physics (Android)
    } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
      // bouncing physics (iOS) scrolls past the top instead
      _pull = atTop ? n.metrics.minScrollExtent - n.metrics.pixels : 0;
    }
    if (_pull > _threshold) {
      _closing = true;
      Navigator.of(context).maybePop();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(onNotification: _onScroll, child: widget.child);
}

/// Title bar used by the tab screens: centered title, optional subtitle and
/// side actions, hairline underneath.
/// Opens the Account tab (set by the app shell). On a phone the account
/// sits top left of each tab, not on the bottom bar (2026-11-21).
VoidCallback? openAccountTab;

/// The account button: top left on a phone, nothing on a computer (the
/// sidebar has Account).
class AccountButton extends StatelessWidget {
  final Color? color;
  const AccountButton({super.key, this.color});
  @override
  Widget build(BuildContext context) {
    final go = openAccountTab;
    if (go == null || MediaQuery.sizeOf(context).width >= 900) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Account',
      onPressed: go,
      icon: Icon(Icons.account_circle_outlined, size: 28, color: color ?? const Color(0xFF3D4B5F)),
    );
  }
}

class TabHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  const TabHeader(this.title, {super.key, this.subtitle, this.leading, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    // Keep the title centered whatever sits either side.
    final side = 48.0 * (actions.length > 1 ? actions.length : 1);
    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
      child: SafeArea(
        bottom: false,
        child: Row(children: [
          SizedBox(width: side, child: Align(alignment: Alignment.centerLeft, child: leading ?? const AccountButton())),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(children: [
                Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: C.ink2)),
                ],
              ]),
            ),
          ),
          SizedBox(
            width: side,
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
          ),
        ]),
      ),
    );
  }
}

/// Tappable box that looks like a text field, for date/time picks.
Widget pickerBox(String text, VoidCallback onTap) => InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0xFFBFC4CC)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(children: [
          Expanded(child: Text(text, style: const TextStyle(fontSize: 17))),
          const Icon(Icons.calendar_today_outlined, size: 20, color: C.ink2),
        ]),
      ),
    );
