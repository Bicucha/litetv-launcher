import 'package:flauncher/lite_tv/tv_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final brightness in Brightness.values) {
    test('focus has a visible background and three-pixel border in $brightness', () {
      final colors = ColorScheme.fromSeed(seedColor: Colors.blue, brightness: brightness);
      final style = tvFocusStyle(colors);
      expect(style.animationDuration, Duration.zero);
      expect(style.backgroundColor?.resolve({WidgetState.focused}), colors.primaryContainer);
      expect(style.foregroundColor?.resolve({WidgetState.focused}), colors.onPrimaryContainer);
      expect(style.side?.resolve({WidgetState.focused})?.width, 3);
      expect(style.side?.resolve({WidgetState.disabled, WidgetState.focused}), isNull);
    });
  }
}
