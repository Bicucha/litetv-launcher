import 'dart:async';

import 'package:flauncher/lite_tv/iptv/library.dart';
import 'package:flauncher/lite_tv/iptv/page.dart';
import 'package:flauncher/lite_tv/platform.dart';
import 'package:flauncher/lite_tv/shell.dart';
import 'package:flauncher/lite_tv/tv_button.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flauncher/providers/wallpaper_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mocks.dart';
import 'mocks.mocks.dart';

class _Platform extends LiteTvPlatform {
  final connectivity = StreamController<ConnectivityStatus>(sync: true);
  final launched = <String>[];
  final homeEvents = StreamController<void>(sync: true);

  @override
  Stream<void> watchHome() => homeEvents.stream;

  @override
  Stream<ConnectivityStatus> watchConnectivity() => connectivity.stream;

  @override
  Future<bool> launchPackage(String packageName) async {
    launched.add(packageName);
    return true;
  }
}

void main() {
  Future<({SettingsService settings, _Platform platform})> load(
    WidgetTester tester, {
    bool realTv = false,
    Map<String, Object> saved = const {},
  }) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = .8;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues(saved);
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final tv = realTv ? IptvLibrary(prefs) : null;
    if (tv != null) addTearDown(tv.dispose);
    final apps = MockAppsService();
    final wallpapers = MockWallpaperService();
    final platform = _Platform();
    when(apps.initialized).thenReturn(true);
    when(apps.categoriesWithApps).thenReturn([]);
    when(apps.applications).thenReturn([
      fakeApp(packageName: 'demo.alpha', name: 'Alpha'),
      fakeApp(packageName: 'demo.beta', name: 'Beta'),
      fakeApp(packageName: 'com.android.vending', name: 'Play Store'),
      fakeApp(packageName: 'demo.hidden', name: 'Hidden', hidden: true),
    ]);
    when(wallpapers.wallpaperBytes).thenReturn(null);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsService>.value(value: settings),
          ChangeNotifierProvider<AppsService>.value(value: apps),
          ChangeNotifierProvider<WallpaperService>.value(value: wallpapers),
        ],
        child: MaterialApp(
          home: LiteTvShell(platform: platform, iptv: tv),
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() {
      unawaited(platform.connectivity.close());
      unawaited(platform.homeEvents.close());
    });
    return (settings: settings, platform: platform);
  }

  testWidgets('returning to Apps restores the last focused tile', (tester) async {
    final environment = await load(tester);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.home');
    final appsTab = find.text('Приложения').first;
    await tester.tap(appsTab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final lastFocus = FocusManager.instance.primaryFocus;
    expect(lastFocus?.debugLabel, contains('demo.beta'));
    expect(find.text('Hidden'), findsNothing);

    await tester.tap(find.text('ТВ'));
    await tester.pumpAndSettle();
    expect(find.text('Телеканалы появятся после подключения IPTV'), findsOneWidget);
    await tester.tap(appsTab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(lastFocus));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(environment.platform.launched, ['demo.beta']);
    expect(environment.settings.recentPackages, ['demo.beta']);
  });

  testWidgets('repeated system HOME closes menus and restores Home focus without remounting', (tester) async {
    final environment = await load(tester);
    await tester.tap(find.text('Установка APK'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    environment.platform.homeEvents.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('ТВ').first);
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'tv');
    final shell = tester.state(find.byType(LiteTvShell));
    environment.platform.homeEvents.add(null);
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'home');
    final focus = FocusManager.instance.primaryFocus;
    expect(focus?.debugLabel, isNot(contains('tv')));
    environment.platform.homeEvents.add(null);
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(LiteTvShell)), same(shell));
    expect(FocusManager.instance.primaryFocus, same(focus));
  });

  testWidgets('HDMI 3 tries the requested input and highlights it in the fallback', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.litetv.launcher/system');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'inputs') {
        return [
          {'id': 'thirty', 'label': 'HDMI 30', 'kind': 'hdmi'},
          {'id': 'three', 'label': 'HDMI 3', 'kind': 'hdmi'},
          {'id': 'dtv', 'label': 'Tuner(DTV)', 'kind': 'tuner'},
        ];
      }
      if (call.method == 'openInput') {
        calls.add(call.arguments as String);
        return 'unavailable';
      }
      throw MissingPluginException();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await load(tester);
    await tester.tap(find.text('HDMI 3'));
    await tester.pumpAndSettle();
    expect(calls, ['three']);
    expect(find.textContaining('Прямой выбор недоступен'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, ['three', 'three']);
  });
  testWidgets('D-pad focus activates tabs without OK', (tester) async {
    final environment = await load(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'tv');
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.tv');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'apps');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, contains('demo.alpha'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'apps');
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.apps');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(environment.settings.workspaceTab, 'store');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.settings');
  });
  testWidgets('native channels arriving after TV opens cannot take focus from the header', (tester) async {
    const channel = MethodChannel('com.litetv.launcher/iptv');
    final pending = Completer<List<Map<String, Object>>>();
    var queries = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'broadcastChannels') {
        queries++;
        return pending.future;
      }
      if (call.method == 'history') return <String>[];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await load(tester, realTv: true, saved: {'tvBrowseSelection': 'станция', 'tvBrowseSource': 'yaos'});
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(queries, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(queries, 1);
    pending.complete([
      {'id': 'tif:1', 'name': 'Станция', 'kind': 'yaos', 'number': '1', 'blocked': false, 'available': true},
    ]);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ChannelTile), matching: find.text('Станция')), findsOneWidget);
    expect(find.text('Открыть штатное ТВ YaOS'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.tv');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.apps');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  void focusChannelTile(WidgetTester tester, int index) {
    final button = tester.widget<TvButton>(
      find.descendant(of: find.byType(ChannelTile).at(index), matching: find.byType(TvButton)),
    );
    button.node.requestFocus();
  }

  // Бегущая строка в блоке расписания может анимироваться, поэтому
  // pumpAndSettle здесь неприменим: прокручиваем кадры вручную.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
  }

  // Лаунчер стартует на главной, поэтому вкладку ТВ открываем нажатием.
  Future<void> openTvTab(WidgetTester tester) async {
    await tester.tap(find.text('ТВ').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
  }

  testWidgets('launcher starts on home even when the TV tab was saved', (tester) async {
    await load(tester, saved: {'workspace_tab': 'tv'});

    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.home');
    expect(find.text('Главная'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('saved content focus is not restored at startup', (tester) async {
    await load(tester, saved: {'workspace_tab': 'tv', 'workspace_content': true});

    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.home');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('arrows at the edge of the header stay in the header', (tester) async {
    await load(tester);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.home');

    for (var press = 0; press < 7; press++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
    }

    expect(FocusManager.instance.primaryFocus?.debugLabel, '_Page.settings');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('focused channel shows its own now and next in one block', (tester) async {
    const channel = MethodChannel('com.litetv.launcher/iptv');
    final now = DateTime.now();
    final currentStart = now.subtract(const Duration(minutes: 10));
    final currentEnd = now.add(const Duration(minutes: 50));
    final nextEnd = currentEnd.add(const Duration(minutes: 45));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'broadcastChannels':
          return [
            {'id': 'tif:1', 'name': 'Первый', 'kind': 'yaos', 'number': '1', 'blocked': false, 'available': true},
            {'id': 'tif:2', 'name': 'Второй', 'kind': 'yaos', 'number': '2', 'blocked': false, 'available': true},
          ];
        case 'history':
          return <String>[];
        case 'broadcastDetails':
          final id = call.arguments as String;
          return {
            'logo': null,
            'programs': id == 'tif:1'
                ? [
                    [currentStart.millisecondsSinceEpoch, currentEnd.millisecondsSinceEpoch, 'Утренний эфир'],
                    [currentEnd.millisecondsSinceEpoch, nextEnd.millisecondsSinceEpoch, 'Дневные новости'],
                  ]
                : <List>[],
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await load(tester, realTv: true, saved: {'tvBrowseSource': 'yaos'});
    await openTvTab(tester);

    expect(find.byType(ChannelTile), findsNWidgets(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    // Пока канал не выбран, окна с расписанием быть не должно.
    expect(find.text('Сейчас'), findsNothing);

    focusChannelTile(tester, 0);
    await settle(tester);
    expect(find.text('Утренний эфир'), findsWidgets);
    expect(find.text('Дневные новости'), findsWidgets);
    final format = DateFormat.Hm();
    expect(
      find.text('${format.format(currentStart.toLocal())}–${format.format(currentEnd.toLocal())}'),
      findsOneWidget,
    );

    focusChannelTile(tester, 1);
    await settle(tester);
    expect(find.text('Утренний эфир'), findsNothing);
    expect(find.text('Нет данных'), findsNWidgets(2));
    expect(FocusManager.instance.primaryFocus?.debugLabel?.toLowerCase(), 'iptv-channel:второй');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(find.text('Сейчас'), findsNothing);
    expect(find.text('Далее'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('late schedule of the previous channel does not replace the focused one', (tester) async {
    const channel = MethodChannel('com.litetv.launcher/iptv');
    final slow = Completer<Map<String, Object?>>();
    final now = DateTime.now();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'broadcastChannels':
          return [
            {'id': 'tif:1', 'name': 'Первый', 'kind': 'yaos', 'number': '1', 'blocked': false, 'available': true},
            {'id': 'tif:2', 'name': 'Второй', 'kind': 'yaos', 'number': '2', 'blocked': false, 'available': true},
          ];
        case 'history':
          return <String>[];
        case 'broadcastDetails':
          final id = call.arguments as String;
          if (id == 'tif:1') return slow.future;
          return {
            'logo': null,
            'programs': [
              [
                now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
                now.add(const Duration(minutes: 55)).millisecondsSinceEpoch,
                'Программа второго',
              ],
            ],
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await load(tester, realTv: true, saved: {'tvBrowseSource': 'yaos'});
    await openTvTab(tester);
    expect(find.byType(ChannelTile), findsNWidgets(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);

    focusChannelTile(tester, 0);
    await settle(tester);
    focusChannelTile(tester, 1);
    await settle(tester);
    expect(find.text('Программа второго'), findsWidgets);

    slow.complete({
      'logo': null,
      'programs': [
        [
          now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
          now.add(const Duration(minutes: 55)).millisecondsSinceEpoch,
          'Программа первого',
        ],
      ],
    });
    await settle(tester);

    expect(find.text('Программа второго'), findsWidgets);
    expect(find.text('Программа первого'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('list mode keeps the schedule block for the focused channel', (tester) async {
    const channel = MethodChannel('com.litetv.launcher/iptv');
    final now = DateTime.now();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'broadcastChannels':
          return [
            {'id': 'tif:1', 'name': 'Первый', 'kind': 'yaos', 'number': '1', 'blocked': false, 'available': true},
            {'id': 'tif:2', 'name': 'Второй', 'kind': 'yaos', 'number': '2', 'blocked': false, 'available': true},
          ];
        case 'history':
          return <String>[];
        case 'broadcastDetails':
          final id = call.arguments as String;
          return {
            'logo': null,
            'programs': [
              [
                now.subtract(const Duration(minutes: 15)).millisecondsSinceEpoch,
                now.add(const Duration(minutes: 45)).millisecondsSinceEpoch,
                id == 'tif:1' ? 'Программа первого' : 'Программа второго',
              ],
            ],
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await load(
      tester,
      realTv: true,
      saved: {'tvBrowseSource': 'yaos', 'iptvList': true},
    );
    await openTvTab(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);

    expect(tester.widget<ChannelTile>(find.byType(ChannelTile).first).list, isTrue);
    expect(
      tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).map((chip) => (chip.label as Text).data),
      ['Все каналы', 'Яндекс ТВ', 'IPTV', 'Антенна'],
    );
    expect(tester.widgetList<FilterChip>(find.byType(FilterChip)).map((chip) => (chip.label as Text).data), ['Избранное']);
    expect(find.text('Сейчас'), findsNothing);

    focusChannelTile(tester, 0);
    await settle(tester);
    expect(find.text('Программа первого'), findsWidgets);

    focusChannelTile(tester, 1);
    await settle(tester);
    expect(find.text('Программа второго'), findsWidgets);
    expect(find.text('Программа первого'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel?.toLowerCase(), 'iptv-channel:второй');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(find.text('Сейчас'), findsNothing);
    expect(find.text('Далее'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('home recent channel focus shows the same schedule block', (tester) async {
    const channel = MethodChannel('com.litetv.launcher/iptv');
    final now = DateTime.now();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'broadcastChannels':
          return [
            {'id': 'tif:1', 'name': 'Первый', 'kind': 'yaos', 'number': '1', 'blocked': false, 'available': true},
          ];
        case 'history':
          return ['tif:1'];
        case 'last':
          return 'tif:1';
        case 'broadcastDetails':
          return {
            'logo': null,
            'programs': [
              [
                now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
                now.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
                'Утренний эфир',
              ],
            ],
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await load(tester, realTv: true, saved: {
      'recent_packages': ['demo.alpha', 'demo.beta'],
    });
    await openTvTab(tester);
    // Каталог уже загружен вкладкой ТВ; возвращаемся на главную.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.text('НЕДАВНИЕ ТЕЛЕКАНАЛЫ'), findsOneWidget);
    expect(find.text('Сейчас'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    final tile = tester.widget<TvButton>(
      find.descendant(of: find.byType(ChannelTile).first, matching: find.byType(TvButton)),
    );
    tile.node.requestFocus();
    await settle(tester);

    expect(find.text('Сейчас'), findsOneWidget);
    expect(find.text('Утренний эфир'), findsWidgets);

    final beta = tester.widget<TvButton>(
      find.ancestor(of: find.text('Beta'), matching: find.byType(TvButton)),
    );
    beta.node.requestFocus();
    await settle(tester);
    expect(find.text('Сейчас'), findsNothing);
    expect(find.text('Далее'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(FocusManager.instance.primaryFocus, beta.node);
    tile.node.requestFocus();
    await settle(tester);
    expect(find.text('Сейчас'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('home history keeps most recent installed apps once and omits obsolete shortcuts', (tester) async {
    await load(
      tester,
      saved: {
        'recent_packages': ['demo.beta', 'uninstalled', 'demo.beta', 'demo.alpha'],
      },
    );
    expect(find.text('НЕДАВНО ЗАПУЩЕННЫЕ ПРИЛОЖЕНИЯ'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Beta')).dx, lessThan(tester.getTopLeft(find.text('Alpha')).dx));
    expect(find.text('Источники сигнала'), findsNothing);
    expect(find.text('Эфирное ТВ'), findsNothing);
    expect(find.text('Sota VPN'), findsNothing);
    expect(find.text('Последний канал'), findsNothing);
  });

  testWidgets('home quick-access labels stay above the footer at large text and maximum overscan', (tester) async {
    final environment = await load(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    await environment.settings.setTextPercent(140);
    await environment.settings.setOverscan(36);
    await environment.settings.setLargeTiles(true);
    await tester.pumpAndSettle();
    final install = find.text('Установка APK');
    final footer = find.text('LiteTV Launcher');
    expect(install, findsOneWidget);
    expect(tester.getBottomLeft(install).dy, lessThan(tester.getTopLeft(footer).dy));
    final tile = find.ancestor(of: install, matching: find.byType(TvButton));
    final viewport = find.ancestor(of: tile, matching: find.byType(ListView));
    expect(tester.getRect(tile).bottom, lessThanOrEqualTo(tester.getRect(viewport).bottom));
  });
  testWidgets('settings persist and network status comes from the platform', (tester) async {
    const system = MethodChannel('com.litetv.launcher/system');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(system, (call) async {
      if (call.method == 'storesAvailable') return ['com.android.vending'];
      throw MissingPluginException();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(system, null));
    final environment = await load(tester);
    expect(find.textContaining('Статус VPN неизвестен'), findsOneWidget);
    environment.platform.connectivity.add(
      const ConnectivityStatus(ConnectivityLevel.limited, ConnectivityLevel.unavailable),
    );
    await tester.pump();
    expect(find.text('Сеть без интернета'), findsOneWidget);
    expect(find.textContaining('VPN отключён'), findsOneWidget);

    await tester.tap(find.text('Настройки').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Тема'));

    await tester.pumpAndSettle();
    expect(environment.settings.darkTheme, false);

    await tester.scrollUntilVisible(find.text('Столбцы сетки'), 130, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Столбцы сетки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7'));
    await tester.pumpAndSettle();
    expect(environment.settings.columns, 7);
    await tester.scrollUntilVisible(find.text('Декоративные анимации'), 130, scrollable: find.byType(Scrollable).first);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -95));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Декоративные анимации'));
    await tester.pumpAndSettle();
    expect(environment.settings.appHighlightAnimationEnabled, false);

    await tester.tap(find.text('Магазин').first);
    await tester.pumpAndSettle();
    expect(find.text('Google Play'), findsOneWidget);
    expect(find.text('Aurora Store'), findsNothing);
  });
}
