import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Middle-click autoscroll, like a browser page or Windows: press the wheel
/// and move the mouse away from where you pressed; the further away, the
/// faster it scrolls. Hold-and-drag stops on release; a quick click keeps
/// scrolling until the next click. Flutter on the web has none of this, so
/// it sends ordinary scroll-wheel events to whatever is under the spot where
/// the wheel was pressed (every list, page and table in the app scrolls).
class MiddleClickScroll extends StatefulWidget {
  final Widget child;
  const MiddleClickScroll({super.key, required this.child});
  @override
  State<MiddleClickScroll> createState() => _MiddleClickScrollState();
}

class _MiddleClickScrollState extends State<MiddleClickScroll> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  Offset? _origin;
  Offset _at = Offset.zero;
  int _device = 0;
  bool _sticky = false;
  DateTime _downAt = DateTime.now();
  Duration _last = Duration.zero;

  /// Pixels around the press point that do nothing (so it can sit still).
  static const _dead = 14.0;

  bool get _on => _origin != null;

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _start(PointerDownEvent e) {
    setState(() {
      _origin = e.position;
      _at = e.position;
      _device = e.device;
      _sticky = false;
      _downAt = DateTime.now();
      _last = Duration.zero;
    });
    _ticker.start();
  }

  void _stop() {
    _ticker.stop();
    if (mounted) setState(() => _origin = null);
  }

  void _down(PointerDownEvent e) {
    if (_on) {
      // Any click while scrolling stops it (the browser does the same).
      _stop();
      return;
    }
    if (e.kind == PointerDeviceKind.mouse && (e.buttons & kMiddleMouseButton) != 0) _start(e);
  }

  void _up(PointerUpEvent e) {
    if (!_on || _sticky) return;
    final quick = DateTime.now().difference(_downAt) < const Duration(milliseconds: 350);
    if (quick && (_at - _origin!).distance < 6) {
      _sticky = true; // a click: keep going until the next click
    } else {
      _stop();
    }
  }

  double _speed(double d) {
    final over = d.abs() - _dead;
    if (over <= 0) return 0;
    // Pixels per second, gentle near the middle and quick further out.
    return d.sign * (over * 6 + over * over * 0.04);
  }

  void _tick(Duration elapsed) {
    final o = _origin;
    if (o == null) return;
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt <= 0 || dt > .2) return;
    final delta = Offset(_speed(_at.dx - o.dx) * dt, _speed(_at.dy - o.dy) * dt);
    if (delta == Offset.zero) return;
    GestureBinding.instance.handlePointerEvent(PointerScrollEvent(
      timeStamp: elapsed,
      kind: PointerDeviceKind.mouse,
      device: _device,
      position: o,
      scrollDelta: delta,
    ));
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerMove: (e) => _at = e.position,
        onPointerHover: (e) => _at = e.position,
        onPointerCancel: (_) => _stop(),
        child: MouseRegion(
          cursor: _on ? SystemMouseCursors.allScroll : MouseCursor.defer,
          child: Stack(children: [
            widget.child,
            if (_origin case final o?)
              Positioned(
                left: o.dx - 14,
                top: o.dy - 14,
                child: IgnorePointer(
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .9),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black26),
                    ),
                    child: const Icon(Icons.unfold_more_rounded, size: 18, color: Colors.black54),
                  ),
                ),
              ),
          ]),
        ),
      );
}
