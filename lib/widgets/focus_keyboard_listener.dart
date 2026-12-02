/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const longPressableKeys = [LogicalKeyboardKey.select, LogicalKeyboardKey.enter, LogicalKeyboardKey.gameButtonA];

class FocusKeyboardListener extends StatefulWidget {
  final WidgetBuilder builder;
  final KeyEventResult Function(LogicalKeyboardKey)? onPressed;
  final KeyEventResult Function(LogicalKeyboardKey)? onLongPress;

  FocusKeyboardListener({Key? key, required this.builder, this.onPressed, this.onLongPress}) : super(key: key);

  @override
  _FocusKeyboardListenerState createState() => _FocusKeyboardListenerState();
}

class _FocusKeyboardListenerState extends State<FocusKeyboardListener> {
  Duration? _keyDownAt;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) => _handleKey(event),
    child: Builder(builder: widget.builder),
  );

  KeyEventResult _handleKey(KeyEvent event) {
    final key = event.logicalKey;
    if (!longPressableKeys.contains(key)) {
      return event is KeyDownEvent || event is KeyRepeatEvent
          ? widget.onPressed?.call(key) ?? KeyEventResult.ignored
          : KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _keyDownAt = event.timeStamp;
      return KeyEventResult.ignored;
    }
    final pressedAt = _keyDownAt;
    if (pressedAt == null) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent &&
        widget.onLongPress != null &&
        event.timeStamp - pressedAt >= const Duration(milliseconds: 500)) {
      _keyDownAt = null;
      return widget.onLongPress?.call(key) ?? KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      _keyDownAt = null;
      return widget.onPressed?.call(key) ?? KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }
}
