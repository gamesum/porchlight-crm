import 'dart:async';
import 'dart:math' as math;
import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Shared pieces for Training and Inventory: animated rings and counts,
/// status chips, entrance motion, skeletons, a stepper and a confetti burst.
/// Everything here goes still when the phone asks for reduced motion.

bool reduceMotion(BuildContext context) => MediaQuery.maybeOf(context)?.disableAnimations ?? false;

Duration motion(BuildContext context, [int ms = 260]) => reduceMotion(context) ? Duration.zero : Duration(milliseconds: ms);

// Dark enough for white text on them and for them as text on white
// (WCAG AA 4.5:1).
const amber = Color(0xFFB45309);
const amberBg = Color(0xFFFFF4E0);
const teal = Color(0xFF047857);
const tealBg = Color(0xFFE6F6EF);
const redBg = Color(0xFFFDECEC);

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + .05) / (min(x, y) + .05);
}

/// [c] darkened just enough to be readable on [bg] (4.5:1, WCAG AA text).
Color inkOn(Color c, Color bg, [double ratio = 4.5]) {
  var h = HSLColor.fromColor(c);
  for (var i = 0; i < 40 && _contrast(h.toColor(), bg) < ratio; i++) {
    h = h.withLightness((h.lightness - .02).clamp(0, 1));
  }
  return h.toColor();
}

/// Rows that have already played their entrance (by tag), so scrolling back
/// to them does not replay it.
final _seen = <String>{};

/// A ring that sweeps from its old value to the new one.
class ProgressRing extends StatelessWidget {
  final double value; // 0..1
  final double size, stroke;
  final Color color;
  final Widget? child;
  final String semantics;
  const ProgressRing({
    super.key,
    required this.value,
    this.size = 56,
    this.stroke = 6,
    this.color = C.blue,
    this.child,
    required this.semantics,
  });

  @override
  Widget build(BuildContext context) => Semantics(
        label: semantics,
        child: ExcludeSemantics(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: value.clamp(0, 1).toDouble()),
            duration: motion(context, 700),
            curve: Curves.easeOutCubic,
            builder: (context, v, _) => SizedBox(
              width: size,
              height: size,
              child: CustomPaint(
                painter: _RingPainter(v, stroke, color),
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(stroke + 2),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: child ?? Text('${(v * 100).round()}%', style: TextStyle(fontSize: size * .24, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class _RingPainter extends CustomPainter {
  final double v, stroke;
  final Color color;
  _RingPainter(this.v, this.stroke, this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final r = Rect.fromLTWH(stroke / 2, stroke / 2, s.width - stroke, s.height - stroke);
    final bg = Paint()
      ..color = color.withValues(alpha: .14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawArc(r, 0, math.pi * 2, false, bg);
    if (v <= 0) return;
    final fg = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = stroke;
    canvas.drawArc(r, -math.pi / 2, math.pi * 2 * v, false, fg);
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.v != v || o.color != color;
}

/// A thin bar that fills smoothly.
class ProgressBar extends StatelessWidget {
  final double value;
  final Color color;
  final double height;
  const ProgressBar({super.key, required this.value, this.color = C.blue, this.height = 6});
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: value.clamp(0, 1).toDouble()),
          duration: motion(context, 600),
          curve: Curves.easeOutCubic,
          builder: (_, v, __) => LinearProgressIndicator(
            value: v,
            minHeight: height,
            color: color,
            backgroundColor: color.withValues(alpha: .14),
          ),
        ),
      );
}

/// Status that never relies on colour alone: an icon and words too.
class StatusChip extends StatelessWidget {
  final String text;
  final IconData icon;
  final Color color, bg;
  final bool dense;
  const StatusChip(this.text, this.icon, this.color, this.bg, {super.key, this.dense = false});

  @override
  Widget build(BuildContext context) {
    final ink = inkOn(color, bg);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? 7 : 9, vertical: dense ? 3 : 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: dense ? 13 : 15, color: ink),
        const SizedBox(width: 4),
        Flexible(
          child: Text(text,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: dense ? 11.5 : 12.5)),
        ),
      ]),
    );
  }
}

/// Rows that drift up and fade in, one after another, the first time.
class FadeSlideIn extends StatefulWidget {
  final int index;
  final Widget child;

  /// What the row is (e.g. 'course-c1'): it plays once per tag, not again
  /// each time a list rebuilds it on scroll.
  final String? tag;
  const FadeSlideIn({super.key, required this.index, required this.child, this.tag});
  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn> {
  bool? play;

  @override
  Widget build(BuildContext context) {
    // Decided once, so a rebuild mid-way never cuts the entrance short.
    play ??= !reduceMotion(context) && widget.index <= 12 && (widget.tag == null || !_seen.contains(widget.tag));
    if (!play!) return widget.child;
    final delay = math.min(widget.index, 10) * 40;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 320 + delay),
      curve: Interval(delay / (320 + delay), 1, curve: Curves.easeOutCubic),
      onEnd: () {
        final t = widget.tag;
        if (t == null) return;
        if (_seen.length > 3000) _seen.clear();
        _seen.add(t);
      },
      builder: (_, v, c) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, (1 - v) * 14), child: c)),
      child: widget.child,
    );
  }
}

/// A number that counts to its new value.
class AnimatedNumber extends StatelessWidget {
  final double value;
  final TextStyle? style;
  final String Function(double) format;
  const AnimatedNumber(this.value, {super.key, this.style, required this.format});
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: value),
        duration: motion(context, 450),
        curve: Curves.easeOutCubic,
        builder: (_, v, __) => Text(format(v), style: style),
      );
}

/// Grey placeholder rows that breathe while the first data loads.
class Skeleton extends StatefulWidget {
  final int rows;
  final double height;
  const Skeleton({super.key, this.rows = 4, this.height = 64});
  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reduceMotion(context)) {
      c.stop();
    } else if (!c.isAnimating) {
      c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Loading',
        child: AnimatedBuilder(
          animation: c,
          builder: (_, __) => Column(children: [
            for (var i = 0; i < widget.rows; i++)
              Container(
                height: widget.height,
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Color.lerp(const Color(0xFFF0F2F5), const Color(0xFFE3E6EB), c.value),
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
          ]),
        ),
      );
}

/// An empty screen that says what to do next.
class EmptyHint extends StatelessWidget {
  final IconData icon;
  final String title, body;
  final String? action;
  final VoidCallback? onAction;
  const EmptyHint(this.icon, this.title, this.body, {super.key, this.action, this.onAction});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(color: C.blue2, shape: BoxShape.circle),
            child: Icon(icon, color: C.blue, size: 34),
          ),
          const SizedBox(height: 14),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(body, textAlign: TextAlign.center, style: const TextStyle(color: C.ink2, fontSize: 14.5, height: 1.35)),
          if (action != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton.icon(onPressed: onAction, icon: const Icon(Icons.add_rounded), label: Text(action!)),
          ],
        ]),
      );
}

/// Inline problem with a way out.
class ErrorBanner extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  const ErrorBanner(this.text, {super.key, this.onRetry});
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        decoration: BoxDecoration(color: redBg, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          const Icon(Icons.error_outline_rounded, color: C.red),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(color: Color(0xFF9B1C1C), fontWeight: FontWeight.w600))),
          if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Try again')),
        ]),
      );
}

/// Big minus / number / plus. Holding a button repeats it. The number can
/// also be typed, so nothing needs a gesture to reach.
class QtyStepper extends StatefulWidget {
  final double value;
  final double step;
  final double min;
  final double? max;
  final String unit;
  final ValueChanged<double> onChanged;

  /// Blank and focused to begin with (a blind count types its number).
  final bool startEmpty;

  /// The box was emptied (a blind count then has no number again).
  final VoidCallback? onCleared;
  const QtyStepper({super.key, required this.value, required this.onChanged, this.step = 1, this.min = 0, this.max, this.unit = '', this.startEmpty = false, this.onCleared});
  @override
  State<QtyStepper> createState() => _QtyStepperState();
}

class _QtyStepperState extends State<QtyStepper> {
  late final TextEditingController t = TextEditingController(text: widget.startEmpty ? '' : fmtNum(widget.value));
  Timer? _hold;

  @override
  void didUpdateWidget(QtyStepper old) {
    super.didUpdateWidget(old);
    // Only when the value changed from outside (a +/- tap), never while typing.
    if (widget.value != old.value && double.tryParse(t.text) != widget.value) t.text = fmtNum(widget.value);
  }

  @override
  void dispose() {
    _hold?.cancel();
    t.dispose();
    super.dispose();
  }

  void _bump(double d) {
    var v = widget.value + d;
    if (v < widget.min) v = widget.min;
    if (widget.max != null && v > widget.max!) v = widget.max!;
    v = (v * 100).roundToDouble() / 100;
    if (v == widget.value) return;
    HapticFeedback.selectionClick();
    widget.onChanged(v);
  }

  Widget _btn(IconData i, String label, double d) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onLongPressStart: (_) => _hold = Timer.periodic(const Duration(milliseconds: 90), (_) => _bump(d)),
          onLongPressEnd: (_) => _hold?.cancel(),
          child: IconButton.filledTonal(
            tooltip: label,
            constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
            onPressed: () => _bump(d),
            icon: Icon(i),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        _btn(Icons.remove_rounded, 'Less', -widget.step),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: 104 * MediaQuery.textScalerOf(context).scale(1), maxWidth: 104 * MediaQuery.textScalerOf(context).scale(1)),
          child: TextField(
            controller: t,
            autofocus: widget.startEmpty,
            decoration: InputDecoration(
              isDense: true,
              hintText: widget.startEmpty ? '?' : null,
              suffixText: widget.unit,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            ),
            onTap: () => t.selection = TextSelection(baseOffset: 0, extentOffset: t.text.length),
            textAlign: TextAlign.center,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, fontFeatures: [FontFeature.tabularFigures()]),
            onChanged: (s) {
              if (s.trim().isEmpty) {
                widget.onCleared?.call();
                return;
              }
              final v = double.tryParse(s);
              if (v != null && v >= widget.min && (widget.max == null || v <= widget.max!)) widget.onChanged(v);
            },
          ),
        ),
        const SizedBox(width: 8),
        _btn(Icons.add_rounded, 'More', widget.step),
      ]);
}

/// 12 → "12", 12.5 → "12.5", 12.25 → "12.25".
String fmtNum(num v) {
  final r = (v * 100).round() / 100;
  return r == r.roundToDouble() ? r.round().toString() : r.toString();
}

/// A one-shot burst of confetti over [child], fired when [fire] turns true.
class Confetti extends StatefulWidget {
  final bool fire;
  final Widget child;
  const Confetti({super.key, required this.fire, required this.child});
  @override
  State<Confetti> createState() => _ConfettiState();
}

class _ConfettiState extends State<Confetti> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  final _bits = <_Bit>[];

  @override
  void initState() {
    super.initState();
    if (widget.fire) WidgetsBinding.instance.addPostFrameCallback((_) => _go());
  }

  @override
  void didUpdateWidget(Confetti old) {
    super.didUpdateWidget(old);
    if (widget.fire && !old.fire) _go();
  }

  void _go() {
    if (!mounted || reduceMotion(context)) return;
    final r = math.Random();
    const colors = [C.blue, teal, amber, Color(0xFFE11D48), Color(0xFF7C3AED)];
    _bits
      ..clear()
      ..addAll(List.generate(70, (i) => _Bit(
            dx: (r.nextDouble() - .5) * 2.2,
            dy: -(r.nextDouble() * 1.6 + .6),
            spin: (r.nextDouble() - .5) * 12,
            color: colors[i % colors.length],
            w: 5 + r.nextDouble() * 5,
          )));
    c.forward(from: 0);
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(clipBehavior: Clip.none, children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: c,
              builder: (_, __) => c.isAnimating ? CustomPaint(painter: _ConfettiPainter(_bits, c.value)) : const SizedBox.shrink(),
            ),
          ),
        ),
      ]);
}

class _Bit {
  final double dx, dy, spin, w;
  final Color color;
  _Bit({required this.dx, required this.dy, required this.spin, required this.color, required this.w});
}

class _ConfettiPainter extends CustomPainter {
  final List<_Bit> bits;
  final double t;
  _ConfettiPainter(this.bits, this.t);
  @override
  void paint(Canvas canvas, Size s) {
    final o = Offset(s.width / 2, s.height * .35);
    final fade = t < .7 ? 1.0 : (1 - (t - .7) / .3);
    for (final b in bits) {
      final x = o.dx + b.dx * s.width * .45 * t;
      final y = o.dy + (b.dy * s.height * .5 * t) + (s.height * .9 * t * t);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(b.spin * t);
      canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: b.w, height: b.w * .5),
          Paint()..color = b.color.withValues(alpha: fade.clamp(0, 1)));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter o) => true;
}

/// The one main button of a screen, pinned at the bottom, at most 460 wide.
class BottomAction extends StatelessWidget {
  final Widget child;
  final Widget? above;
  const BottomAction({super.key, required this.child, this.above});
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(mainAxisSize: MainAxisSize.min, children: [if (above != null) above!, child]),
              ),
            ),
          ),
        ),
      );
}

/// Section title with an optional trailing action, used down both screens.
class SectionHead extends StatelessWidget {
  final String title;
  final String? action;
  final VoidCallback? onAction;
  const SectionHead(this.title, {super.key, this.action, this.onAction});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 6, 0, 8),
        child: Row(children: [
          Expanded(child: Semantics(header: true, child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)))),
          if (action != null && onAction != null) TextButton(onPressed: onAction, child: Text(action!)),
        ]),
      );
}

/// A rounded bordered card, the look every list row here shares.
class Panel extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final Color? border, color;
  const Panel({super.key, required this.child, this.onTap, this.padding = const EdgeInsets.all(14), this.border, this.color});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: color ?? Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: border ?? C.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
        ),
      );
}
