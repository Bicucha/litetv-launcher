import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tv_focus.dart';

class TvTextField extends StatefulWidget {
  const TvTextField({
    super.key,
    required this.decoration,
    this.controller,
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
    this.keyboardType,
    this.obscureText = false,
    this.inputFormatters,
    this.maxLength,
  });

  final InputDecoration decoration;
  final TextEditingController? controller;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType? keyboardType;
  final bool obscureText;
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;

  @override
  State<TvTextField> createState() => _TvTextFieldState();
}

class _TvTextFieldState extends State<TvTextField> with WidgetsBindingObserver {
  final _navigation = FocusNode();
  final _editor = FocusNode();
  final _owned = TextEditingController();
  bool _editing = false;
  bool _keyboardShown = false;

  TextEditingController get _controller => widget.controller ?? _owned;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _editor.addListener(_editorFocusChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _editor.removeListener(_editorFocusChanged);
    _navigation.dispose();
    _editor.dispose();
    _owned.dispose();
    super.dispose();
  }

  void _editorFocusChanged() {
    if (_editing && !_editor.hasFocus) _finish(restore: false);
  }

  @override
  void didChangeMetrics() {
    if (!_editing) return;
    if (View.of(context).viewInsets.bottom > 0) {
      _keyboardShown = true;
    } else if (_keyboardShown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editing && View.of(context).viewInsets.bottom == 0) _finish();
      });
    }
  }

  void _start() {
    if (!widget.enabled || _editing) return;
    setState(() {
      _editing = true;
      _keyboardShown = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) _editor.requestFocus();
    });
  }

  void _finish({bool restore = true}) {
    if (!_editing) return;
    setState(() => _editing = false);
    if (restore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editing && widget.enabled) _navigation.requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_editing) {
      return Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
            _finish();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TextField(
          controller: _controller,
          focusNode: _editor,
          decoration: widget.decoration,
          enabled: widget.enabled,
          obscureText: widget.obscureText,
          inputFormatters: widget.inputFormatters,
          maxLength: widget.maxLength,
          keyboardType: widget.keyboardType,
          textInputAction: TextInputAction.done,
          onChanged: widget.onChanged,
          onSubmitted: (value) {
            _finish();
            widget.onSubmitted?.call(value);
          },
        ),
      );
    }
    final theme = Theme.of(context);
    return TvFocusRegion(
      child: InkWell(
        focusNode: _navigation,
        onTap: widget.enabled ? _start : null,
        child: ValueListenableBuilder(
          valueListenable: _controller,
          builder: (context, value, _) {
            final text = widget.obscureText ? List.filled(value.text.length, '•').join() : value.text;
            return InputDecorator(
              decoration: widget.decoration.copyWith(enabled: widget.enabled),
              isEmpty: text.isEmpty,
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge),
            );
          },
        ),
      ),
    );
  }
}
