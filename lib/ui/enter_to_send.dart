import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wraps a chat box so a keyboard's Enter sends and Shift+Enter starts a new
/// line (the Claude chats). [onSend] null (busy) leaves Enter doing nothing.
/// Enter while a word is still being composed (an IME) goes to the IME.
class EnterToSend extends StatelessWidget {
  const EnterToSend({super.key, required this.controller, required this.onSend, required this.child});
  final TextEditingController controller;
  final VoidCallback? onSend;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, e) {
          final enter = e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter;
          if (!enter || HardwareKeyboard.instance.isShiftPressed || controller.value.composing.isValid) return KeyEventResult.ignored;
          // Swallow the repeat and the key-up too, so no newline slips in.
          if (e is KeyDownEvent && onSend != null) onSend!();
          return KeyEventResult.handled;
        },
        child: child,
      );
}
