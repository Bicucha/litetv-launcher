import 'package:flauncher/lite_tv/startup_probe.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('com.litetv.launcher/method');

  List<MethodCall> recordCalls() {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    return calls;
  }

  Map<String, Object?>? argumentsOf(List<MethodCall> calls, String key) {
    for (final call in calls) {
      final arguments = call.arguments;
      if (call.method == 'perfStartup' && arguments is Map && arguments.containsKey(key)) {
        return Map<String, Object?>.from(arguments);
      }
    }
    return null;
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    StartupProbe.enabled = false;
    StartupProbe.skipInventory = false;
  });

  testWidgets('diagnostics stay disabled when the entrypoint receives no arguments', (tester) async {
    final calls = recordCalls();

    StartupProbe.initialize(const [], 0, 0);
    StartupProbe.appCache(12);
    StartupProbe.focusAvailable();
    StartupProbe.navigation(1700000000000000, 22, 900, 1500);
    await tester.pump();

    expect(StartupProbe.enabled, isFalse);
    expect(calls, isEmpty);
  });

  testWidgets('diagnostics report Dart phases when measurement is requested', (tester) async {
    final calls = recordCalls();

    StartupProbe.initialize(const ['--litetv-measure'], 3, 7);
    StartupProbe.appCache(42);
    await tester.pump();

    expect(StartupProbe.enabled, isTrue);
    expect(StartupProbe.skipInventory, isFalse);
    expect(argumentsOf(calls, 'dart_binding'), {'dart_binding': 3, 'shared_preferences': 7});
    expect(argumentsOf(calls, 'dart_app_cache'), {'dart_app_cache': 42});
  });

  testWidgets('remote events are forwarded only for measured navigation', (tester) async {
    final calls = recordCalls();

    StartupProbe.initialize(const ['--litetv-measure'], 0, 0);
    StartupProbe.navigation(1700000000000000, 22, 900, 1500);
    await tester.pump();

    final navigation = calls.firstWhere((call) => call.method == 'perfNavigation');
    expect(navigation.arguments, {'stamp': 1700000000000000, 'key': 22, 'focusUs': 900, 'callbackUs': 1500});
  });

  testWidgets('inventory skip requires an explicit argument', (tester) async {
    recordCalls();

    StartupProbe.initialize(const ['--litetv-measure', '--litetv-skip-inventory'], 0, 0);
    await tester.pump();

    expect(StartupProbe.enabled, isTrue);
    expect(StartupProbe.skipInventory, isTrue);
  });
}
