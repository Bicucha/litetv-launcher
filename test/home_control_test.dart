import 'package:flauncher/lite_tv/iptv/library.dart';
import 'package:flauncher/lite_tv/setup/dependencies.dart';
import 'package:flauncher/lite_tv/setup/wizard.dart';
import 'package:flauncher/lite_tv/system/platform_system.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/lite_tv/system/system_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _System extends PlatformSystem {
  var isHome = false;
  var selection = false;
  int requests = 0;

  @override
  Future<DeviceReport> report() async => DeviceReport(
    model: 'TV',
    sdk: 30,
    abis: const ['armeabi-v7a'],
    isHome: isHome,
    homeComponent: isHome ? 'com.litetv.launcher/.MainActivity' : 'stock/.Home',
  );

  @override
  Future<String> requestHome() async {
    requests++;
    isHome = selection;
    return isHome ? 'selected' : 'unchanged';
  }
}

void main() {
  testWidgets('HOME result comes from the handler and focus has a static high-contrast outline', (tester) async {
    final system = _System();
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: {
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        home: Scaffold(body: HomeControlPanel(english: false, system: system)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('stock/.Home'), findsOneWidget);
    final primary = find.widgetWithText(FilledButton, 'Назначить LiteTV основным');
    final button = tester.widget<FilledButton>(primary);
    expect(button.style?.side?.resolve({WidgetState.focused})?.width, 3);
    expect(button.style?.backgroundColor?.resolve({WidgetState.focused}), isNotNull);
    expect(button.style?.animationDuration, Duration.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(system.requests, 1);
    expect(find.textContaining('LiteTV не стала обработчиком HOME'), findsOneWidget);
    system.selection = true;
    await tester.tap(primary);
    await tester.pumpAndSettle();
    expect(find.text('LiteTV — основной лаунчер Android.'), findsOneWidget);
  });

  testWidgets('the first setup page offers HOME immediately and can be skipped', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final manager = DependencyManager(prefs);
    final library = IptvLibrary(prefs);
    addTearDown(library.dispose);
    final settings = SettingsService(prefs);
    addTearDown(settings.dispose);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformSystem.channel, (call) async => <String, dynamic>{});
    addTearDown(() => messenger.setMockMethodCallHandler(PlatformSystem.channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: SetupWizard(
          manager: manager,
          iptv: library,
          settings: settings,
          english: false,
          onInstalled: () async {},
          launch: (_) async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Первоначальная настройка · 1/6'), findsOneWidget);
    expect(find.text('Назначить LiteTV основным'), findsOneWidget);
    await tester.tap(find.text('Продолжить без назначения'));
    await tester.pumpAndSettle();
    expect(find.text('Первоначальная настройка · 2/6'), findsOneWidget);
    expect(manager.step, 1);
  });
}
