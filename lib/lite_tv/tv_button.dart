import 'package:flauncher/widgets/focus_keyboard_listener.dart';
import 'package:flutter/material.dart';

class TvButton extends StatefulWidget {
  const TvButton({
    super.key,
    required this.node,
    required this.onPressed,
    required this.builder,
    this.onLongPress,
    this.onFocus,
    this.onFocusChange,
    this.onKey,
    this.autofocus = false,
  });

  final FocusNode node;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onFocus;
  final ValueChanged<bool>? onFocusChange;
  final FocusOnKeyEventCallback? onKey;
  final Widget Function(BuildContext, bool) builder;
  final bool autofocus;

  @override
  State<TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<TvButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => FocusKeyboardListener(
    onPressed: (key) {
      if (!longPressableKeys.contains(key)) return KeyEventResult.ignored;
      widget.onPressed();
      return KeyEventResult.handled;
    },
    onLongPress: widget.onLongPress == null
        ? null
        : (_) {
            widget.onLongPress!();
            return KeyEventResult.handled;
          },
    builder: (_) => Focus(
      focusNode: widget.node,
      autofocus: widget.autofocus,
      onKeyEvent: widget.onKey,
      onFocusChange: (focused) {
        if (!mounted) return;
        setState(() => _focused = focused);
        if (focused) widget.onFocus?.call();
        widget.onFocusChange?.call(focused);
      },
      child: Semantics(
        button: true,
        onTap: widget.onPressed,
        onLongPress: widget.onLongPress,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: () {
            widget.node.requestFocus();
            widget.onPressed();
          },
          onLongPress: widget.onLongPress,
          child: widget.builder(context, _focused),
        ),
      ),
    ),
  );
}
