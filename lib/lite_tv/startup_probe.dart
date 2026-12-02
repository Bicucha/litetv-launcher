import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class StartupProbe {
  static const _channel = MethodChannel('com.litetv.launcher/method');
  static bool enabled = false;
  static bool skipInventory = false;
  static bool _focusAvailable = false;
  static int _frames = 0;

  static void initialize(List<String> args, int bindingMs, int preferencesMs) {
    enabled = args.contains('--litetv-measure');
    if (!enabled) return;
    skipInventory = args.contains('--litetv-skip-inventory');

    unawaited(_send('perfStartup', {'dart_binding': bindingMs, 'shared_preferences': preferencesMs}));
    WidgetsBinding.instance.addTimingsCallback(_timings);
  }

  static void appCache(int milliseconds) {
    if (enabled) unawaited(_send('perfStartup', {'dart_app_cache': milliseconds}));
  }

  static void focusAvailable() {
    if (!enabled || _focusAvailable) return;
    _focusAvailable = true;
    unawaited(_send('perfFocusAvailable'));
  }

  static void navigation(int stamp, int key, int focusUs, int callbackUs) {
    if (!enabled) return;
    unawaited(_send('perfNavigation', {'stamp': stamp, 'key': key, 'focusUs': focusUs, 'callbackUs': callbackUs}));
  }

  static void _timings(List<FrameTiming> timings) {
    final frames = [
      for (final frame in timings.take((256 - _frames).clamp(0, 32)))
        [frame.buildDuration.inMicroseconds, frame.rasterDuration.inMicroseconds, frame.totalSpan.inMicroseconds],
    ];
    if (frames.isEmpty) return;
    _frames += frames.length;
    if (_frames >= 256) WidgetsBinding.instance.removeTimingsCallback(_timings);
    unawaited(_send('perfFrames', frames));
  }

  static Future<void> _send(String method, [Object? payload]) async {
    try {
      await _channel.invokeMethod<void>(method, payload);
    } on PlatformException {
      // Diagnostics must not interrupt navigation.
    } on MissingPluginException {
      // Applies to tests and other embedders.
    }
  }
}
