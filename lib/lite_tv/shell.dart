import 'package:flauncher/lite_tv/tv_focus.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flauncher/database.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flauncher/providers/wallpaper_service.dart';
import 'package:flauncher/widgets/application_info_panel.dart';
import 'package:flauncher/widgets/settings/categories_panel_page.dart';
import 'package:flauncher/widgets/settings/settings_panel.dart';
import 'package:flauncher/widgets/settings/wallpaper_panel_page.dart';
import 'package:flauncher/widgets/settings/flauncher_about_dialog.dart';
import 'package:flauncher/widgets/time_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import 'ambient/dialog.dart';
import 'iptv/catalog.dart';
import 'iptv/guide_bar.dart';
import 'iptv/library.dart';
import 'iptv/page.dart';
import 'iptv/parental_dialog.dart';
import 'platform.dart';
import 'startup_probe.dart';
import 'sections/store_page.dart';
import 'sections/tv_page.dart';
import 'tv_button.dart';
import 'system/platform_system.dart';
import 'system/system_dialogs.dart';

enum _Page {
  home('Главная', 'Home'),
  tv('ТВ', 'TV'),
  apps('Приложения', 'Apps'),
  store('Магазин', 'Store'),
  settings('Настройки', 'Settings');

  const _Page(this.ru, this.en);
  final String ru;
  final String en;
}

const _packageId = 'com.litetv.launcher';

class LiteTvShell extends StatefulWidget {
  const LiteTvShell({super.key, this.platform = const LiteTvPlatform(), this.tvPage, this.iptv, this.setupBuilder});

  final LiteTvPlatform platform;
  final Widget? tvPage;
  final IptvLibrary? iptv;
  final WidgetBuilder? setupBuilder;

  @override
  State<LiteTvShell> createState() => _LiteTvShellState();
}

class _LiteTvShellState extends State<LiteTvShell> {
  final _network = ValueNotifier(ConnectivityStatus.unknown);
  final _body = FocusScopeNode(debugLabel: 'LiteTV content');
  final _nodes = <Object, FocusNode>{};
  final _lastFocused = <_Page, Object>{};
  late final StreamSubscription<ConnectivityStatus> _networkUpdates;
  late final StreamSubscription<void> _homeEvents;
  bool _homeScheduled = false;
  Timer? _restoreHistory;
  ({int stamp, int key, FocusNode? before, Stopwatch elapsed})? _navigationSample;
  late final SettingsService _workspace;
  late _Page _page;
  final _scroll = <_Page, ScrollController>{};
  ScrollController _controller(_Page page) =>
      _scroll.putIfAbsent(page, () => ScrollController(initialScrollOffset: _workspace.workspaceOffset(page.name)));
  var _initialFocus = true;
  bool _contentActive = false;
  // Канал, выбранный на главной, для блока «Сейчас» и «Далее».
  ({(_Page, String) key, IptvChannel channel})? _homeGuide;
  // Обложки декодируются со следующего кадра после первого показа главной.
  bool _paintImages = false;

  FocusNode _node(Object key) => _nodes.putIfAbsent(key, () => FocusNode(debugLabel: key.toString()));

  String _t(String ru, String en) => context.read<SettingsService>().interfaceLanguage == 'en' ? en : ru;

  String _label(_Page page) => _t(page.ru, page.en);

  @override
  void initState() {
    super.initState();
    _workspace = context.read<SettingsService>();
    // После включения телевизора лаунчер открывает главную: последний канал
    // не должен подменять последнее использованное состояние.
    _page = _Page.home;
    if (widget.iptv != null) {
      _restoreHistory = Timer(const Duration(seconds: 4), () => unawaited(widget.iptv!.prepare()));
    }
    _homeEvents = widget.platform.watchHome().listen((_) => _returnHome(), onError: (Object _) {});
    HardwareKeyboard.instance.addHandler(_trackRemote);
    FocusManager.instance.addListener(_trackFocus);
    _networkUpdates = widget.platform.watchConnectivity().listen(
      (status) => _network.value = status,
      onError: (Object _) => _network.value = ConnectivityStatus.unknown,
    );
  }

  @override
  void dispose() {
    _restoreHistory?.cancel();
    HardwareKeyboard.instance.removeHandler(_trackRemote);
    FocusManager.instance.removeListener(_trackFocus);
    unawaited(_networkUpdates.cancel());
    unawaited(_homeEvents.cancel());
    _network.dispose();
    _body.dispose();
    for (final node in _nodes.values) {
      node.dispose();
    }
    for (final controller in _scroll.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _markStartup(String method) async {
    try {
      await const MethodChannel('com.litetv.launcher/method').invokeMethod<void>(method);
    } on MissingPluginException {
      // The Android bridge is absent in widget tests.
    }
  }

  bool _trackRemote(KeyEvent event) {
    if (event is KeyDownEvent &&
        [
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowRight,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
        ].contains(event.logicalKey)) {
      if (StartupProbe.enabled && !event.synthesized) {
        final key = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowUp => 19,
          LogicalKeyboardKey.arrowDown => 20,
          LogicalKeyboardKey.arrowLeft => 21,
          _ => 22,
        };
        _navigationSample = (
          stamp: event.timeStamp.inMicroseconds,
          key: key,
          before: FocusManager.instance.primaryFocus,
          elapsed: Stopwatch()..start(),
        );
      }
    }
    return false;
  }

  void _trackFocus() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus is FocusScopeNode || focus.context?.mounted != true) return;
    StartupProbe.focusAvailable();
    final sample = _navigationSample;
    if (sample == null || identical(sample.before, focus)) return;
    _navigationSample = null;
    final focusUs = sample.elapsed.elapsedMicroseconds;
    if (focusUs > 1500000) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(FocusManager.instance.primaryFocus, focus)) return;
      StartupProbe.navigation(sample.stamp, sample.key, focusUs, sample.elapsed.elapsedMicroseconds);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  List<FocusNode> _contentNodes() => _nodes.values
      .where((node) => node.context?.mounted == true && node.canRequestFocus && node.ancestors.contains(_body))
      .toList();

  void _restoreContent() {
    final candidates = _contentNodes();
    final selectedChannel = _page == _Page.tv ? widget.iptv?.browseSelection : null;
    final savedChannel = selectedChannel == null
        ? null
        : _body.traversalDescendants.where((node) => node.debugLabel == 'iptv-channel:$selectedChannel').firstOrNull;
    final prior = _body.focusedChild;
    if (prior != null && prior.context?.mounted == true && prior.canRequestFocus) {
      prior.requestFocus();
      return;
    }
    if (savedChannel != null) {
      savedChannel.requestFocus();
      unawaited(Scrollable.ensureVisible(savedChannel.context!, duration: Duration.zero));
      return;
    }
    final saved = _workspace.workspaceFocus(_page.name);
    final remembered = _nodes[_lastFocused[_page] ?? (saved == null ? null : (_page, saved))];
    if (remembered != null && candidates.contains(remembered)) {
      remembered.requestFocus();
      unawaited(Scrollable.ensureVisible(remembered.context!, duration: Duration.zero));
      return;
    }
    if (candidates.isEmpty) {
      if (_body.traversalDescendants.isNotEmpty) {
        _body.traversalDescendants.first.requestFocus();
      }
      return;
    }
    candidates.sort((left, right) {
      final leftCenter = left.rect.center;
      final rightCenter = right.rect.center;
      final vertical = (leftCenter.dy - rightCenter.dy).round();
      return vertical.abs() > 8 ? vertical : leftCenter.dx.compareTo(rightCenter.dx);
    });
    candidates.first.requestFocus();
  }

  void _activate(_Page page) {
    if (_page == page) return;
    setState(() {
      _page = page;
      _contentActive = false;
    });
    unawaited(_workspace.saveWorkspaceTab(page.name));
    unawaited(_workspace.saveWorkspaceContent(false));
  }

  void _open(_Page page, {bool content = false}) {
    _node(page).requestFocus();
    _activate(page);
    if (content) _enterContent();
  }

  void _enterContent() {
    final page = _page;
    if (!_contentActive) setState(() => _contentActive = true);
    unawaited(_workspace.saveWorkspaceContent(true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _page == page && _contentActive) _restoreContent();
    });
  }

  void _leaveContent() {
    if (_contentActive) setState(() => _contentActive = false);
    unawaited(_workspace.saveWorkspaceContent(false));
    _node(_page).requestFocus();
  }

  void _returnHome() {
    if (_homeScheduled) return;
    _homeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeScheduled = false;
      if (!mounted) return;
      final tv = widget.iptv;
      if (tv != null) unawaited(tv.refreshHistory());
      final route = ModalRoute.of(context);
      final hadMenu = route?.isCurrent == false;
      if (_page == _Page.home && !hadMenu && !_contentActive) return;
      if (hadMenu) Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
      _open(_Page.home);
      _leaveContent();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _back() async {
    if (_contentActive || _body.hasFocus) {
      _leaveContent();
      return;
    }
    if (_page != _Page.home) {
      _open(_Page.home);
      return;
    }
    final apps = context.read<AppsService>();
    if (await apps.isDefaultLauncher()) {
      await apps.startAmbientMode();
    } else {
      await SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final apps = context.watch<AppsService>();
    final wallpapers = context.watch<WallpaperService>();
    final installed = {for (final app in apps.applications) app.packageName: app};
    final visible = <String, App>{};
    for (final app in [
      for (final category in apps.categoriesWithApps) ...category.applications,
      ...apps.applications,
    ]) {
      if (!app.hidden && app.packageName != _packageId) {
        visible.putIfAbsent(app.packageName, () => app);
      }
    }
    if (_initialFocus && apps.initialized) {
      _initialFocus = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
        unawaited(_markStartup('uiReady'));
        if (!_paintImages) setState(() => _paintImages = true);
        final focus = FocusManager.instance.primaryFocus;
        if (focus != null && focus is! FocusScopeNode && focus.context?.mounted == true) StartupProbe.focusAvailable();
        // Фокус содержимого после включения не восстанавливается: лаунчер
        // открывается на главной с фокусом в шапке, иначе стрелки уходят в плитки.
        _node(_Page.home).requestFocus();
      });
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Shortcuts(
        shortcuts: const {SingleActivator(LogicalKeyboardKey.gameButtonB): _BackIntent()},
        child: Actions(
          actions: {_BackIntent: CallbackAction<_BackIntent>(onInvoke: (_) => unawaited(_back()))},
          child: Scaffold(
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) => FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    width: 960,
                    height: math.max(480.0, constraints.maxHeight * 960 / constraints.maxWidth),
                    child: _frame(settings, wallpapers, visible, installed, apps.initialized),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _frame(
    SettingsService settings,
    WallpaperService wallpapers,
    Map<String, App> visible,
    Map<String, App> installed,
    bool loaded,
  ) {
    final colors = Theme.of(context).colorScheme;
    final activeTab = _page;
    final custom = settings.useCustomWallpaper;
    final bytes = wallpapers.wallpaperBytes;
    final recent = settings.recentPackages.toSet().map((id) => visible[id]).whereType<App>().toList();
    final pinnedApps = settings.favoritesFor(visible.keys.toSet());
    // Фон с полноэкранным изображением и цветовым фильтром живёт в собственном
    // слое: при смене фокуса перерисовывается только содержимое, а растр фона
    // берётся из кэша. Внешний вид не меняется.
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surface,
              gradient: custom && bytes == null ? wallpapers.gradient.gradient : null,
              image: custom && bytes != null
                  ? DecorationImage(
                      image: MemoryImage(bytes),
                      fit: BoxFit.cover,
                      colorFilter: ColorFilter.mode(colors.surface.withValues(alpha: .75), BlendMode.srcOver),
                    )
                  : null,
            ),
          ),
        ),
        Padding(
        padding: EdgeInsets.fromLTRB(
          40.0 + settings.overscan,
          25.0 + settings.overscan,
          40.0 + settings.overscan,
          15.0 + settings.overscan,
        ),
        child: Column(
          children: [
            _header(),
            SizedBox(height: _compactLayout(settings) ? 12 : 30),
            Expanded(
              child: FocusScope(
                node: _body,
                descendantsAreFocusable: _contentActive,
                onKeyEvent: (_, event) {
                  final current = FocusManager.instance.primaryFocus;
                  if (current?.context?.mounted != true ||
                      event is! KeyDownEvent ||
                      event.logicalKey != LogicalKeyboardKey.arrowUp) {
                    return KeyEventResult.ignored;
                  }
                  final hasRowAbove = _body.traversalDescendants.any(
                    (node) => node.context?.mounted == true && node.rect.center.dy < current!.rect.center.dy - 8,
                  );
                  if (hasRowAbove) return KeyEventResult.ignored;
                  _leaveContent();
                  return KeyEventResult.handled;
                },
                child: FocusTraversalGroup(
                  child: NotificationListener<ScrollEndNotification>(
                    onNotification: (event) {
                      if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
                        unawaited(_workspace.saveWorkspaceOffset(activeTab.name, event.metrics.pixels));
                      }
                      return false;
                    },
                    child: KeyedSubtree(
                      key: PageStorageKey(_page.name),
                      child: switch (_page) {
                        _Page.home =>
                          widget.iptv == null
                              ? _home(recent, visible, settings, pinnedApps)
                              : ListenableBuilder(
                                  listenable: widget.iptv!,
                                  builder: (_, _) => _home(recent, visible, settings, pinnedApps),
                                ),
                        _Page.tv =>
                          widget.tvPage ??
                              (widget.iptv == null
                                  ? TvPage(english: _english)
                                  : IptvPage(
                                      library: widget.iptv!,
                                      english: _english,
                                      contentActive: _contentActive,
                                      scrollController: _controller(_Page.tv),
                                    )),
                        _Page.apps => _applications(visible.values, loaded, settings, pinnedApps),
                        _Page.store => StorePage(
                          english: settings.interfaceLanguage == 'en',
                          isInstalled: installed.containsKey,
                          preferred: settings.storePreference,
                          launch: _launch,
                          scrollController: _controller(_Page.store),
                        ),
                        _Page.settings => _settings(settings),
                      },
                    ),
                  ),
                ),
              ),
            ),
            if (_page == _Page.home && _contentActive && _homeGuide != null) ...[
              const SizedBox(height: 8),
              ChannelGuideBar(library: widget.iptv!, channel: _homeGuide!.channel, english: _english),
            ],
            const SizedBox(height: 10),
            Divider(color: colors.outlineVariant, height: 12),
            _footer(),
          ],
        ),
        ),
      ],
    );
  }

  Widget _header() {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Lite'),
              TextSpan(
                text: 'TV',
                style: TextStyle(color: colors.primary),
              ),
            ],
          ),
          style: TextStyle(color: colors.onSurface, fontSize: 29, fontWeight: FontWeight.w800),
        ),
        const SizedBox(width: 28),
        Expanded(
          child: Row(
            children: [
              for (final page in _Page.values)
                Expanded(
                  child: TvButton(
                    node: _node(page),
                    autofocus: page == _page,
                    onFocus: () => _activate(page),
                    onPressed: () => _open(page),
                    onKey: (_, event) {
                      if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
                      final key = event.logicalKey;
                      if (key == LogicalKeyboardKey.arrowDown) {
                        _enterContent();
                        return KeyEventResult.handled;
                      }
                      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
                        final index = page.index + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
                        // На краю ряда шапки событие остаётся здесь: иначе оно
                        // проваливается в обход и переводит фокус в содержимое.
                        if (index < 0 || index >= _Page.values.length) return KeyEventResult.handled;
                        _open(_Page.values[index]);
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    builder: (_, focused) {
                      final selected = page == _page;
                      return Container(
                        height: 40,
                        margin: const EdgeInsets.only(right: 5),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? colors.primaryContainer : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: focused ? colors.primary : Colors.transparent, width: 2),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _label(page),
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(color: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 14),
        ValueListenableBuilder(
          valueListenable: _network,
          builder: (_, status, child) => Row(
            children: [
              Semantics(
                label: _networkLabel(status.internet),
                child: Icon(
                  status.internet == ConnectivityLevel.available ? Icons.wifi : Icons.wifi_off,
                  size: 17,
                  color: _statusColor(status.internet),
                ),
              ),
              const SizedBox(width: 13),
              Icon(Icons.circle, size: 10, color: _statusColor(status.vpn)),
              const SizedBox(width: 5),
              Text('VPN', style: TextStyle(color: _statusColor(status.vpn), fontSize: 13)),
            ],
          ),
        ),
        const SizedBox(width: 22),
        const SizedBox(
          width: 69,
          child: Align(alignment: Alignment.centerRight, child: TimeWidget()),
        ),
      ],
    );
  }

  Widget _footer() => ValueListenableBuilder(
    valueListenable: _network,
    builder: (_, status, child) {
      final vpn = switch (status.vpn) {
        ConnectivityLevel.available => _t('VPN подключён', 'VPN connected'),
        ConnectivityLevel.unavailable => _t('VPN отключён', 'VPN disconnected'),
        _ => _t('Статус VPN неизвестен', 'VPN status unknown'),
      };
      return Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    '●  $vpn',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: _statusColor(status.vpn), fontSize: 12),
                  ),
                ),
                const SizedBox(width: 18),
                Flexible(
                  child: Text(
                    _networkLabel(status.internet),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: _statusColor(status.internet), fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            'LiteTV Launcher',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
          ),
        ],
      );
    },
  );

  Color _statusColor(ConnectivityLevel state) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return switch (state) {
      ConnectivityLevel.available => dark ? const Color(0xff64dba9) : const Color(0xff006b48),
      ConnectivityLevel.limited ||
      ConnectivityLevel.unknown => dark ? const Color(0xffffce71) : const Color(0xff795300),
      ConnectivityLevel.unavailable => Theme.of(context).colorScheme.onSurfaceVariant,
    };
  }

  String _networkLabel(ConnectivityLevel state) => switch (state) {
    ConnectivityLevel.available => _t('Сеть подключена', 'Internet connected'),
    ConnectivityLevel.limited => _t('Сеть без интернета', 'No internet access'),
    ConnectivityLevel.unavailable => _t('Сети нет', 'Offline'),
    ConnectivityLevel.unknown => _t('Статус сети неизвестен', 'Network status unknown'),
  };

  bool _compactLayout(SettingsService settings) => settings.overscan >= 24 || settings.textPercent >= 125;

  Widget _home(List<App> recent, Map<String, App> visible, SettingsService settings, Set<String> pinnedApps) {
    final compact = _compactLayout(settings);
    final tv = widget.iptv;
    final recentTv = tv?.recentChannels.take(12).toList() ?? const <IptvChannel>[];
    final favoriteApps = pinnedApps.map((id) => visible[id]).whereType<App>().toList();
    final favorites = tv?.favorites ?? const <IptvChannel>[];
    final blocks = <String, List<Widget>>{
      if (recent.isNotEmpty)
        'recent': [
          _caption(_t('Недавно запущенные приложения', 'Recently opened apps')),
          const SizedBox(height: 8),
          _homeRow(
            'apps-history',
            recent.map((app) => app.packageName).toList(),
            (_, index) => _appCard(recent[index], settings, 'recent', pinnedApps),
          ),
        ],
      if (tv != null && recentTv.isNotEmpty)
        'recentTv': [
          _caption(_t('Недавние телеканалы', 'Recent channels')),
          const SizedBox(height: 8),
          _homeRow(
            'tv-history',
            recentTv.map((channel) => channel.id).toList(),
            (_, index) => _homeChannel(tv, recentTv[index], 'recent-tv'),
          ),
        ],
      if (favoriteApps.isNotEmpty)
        'featured': [
          _caption(_t('Избранные приложения', 'Favorite apps')),
          const SizedBox(height: 8),
          _homeRow(
            'favorites-apps',
            favoriteApps.map((app) => app.packageName).toList(),
            (_, index) => _appCard(favoriteApps[index], settings, 'pinned', pinnedApps),
          ),
        ],
      'quick': [
        _caption(_t('Быстрый доступ', 'Quick access')),
        SizedBox(height: compact ? 8 : 14),
        Row(
          children: [
            _quick(
              'tv',
              _t('Телеканалы', 'TV channels'),
              Icons.live_tv_outlined,
              () => _open(_Page.tv, content: true),
              compact: compact,
            ),
            _quick('hdmi1', 'HDMI 1', Icons.settings_input_hdmi, () => _openInput(port: 1), compact: compact),
            _quick('hdmi2', 'HDMI 2', Icons.settings_input_hdmi, () => _openInput(port: 2), compact: compact),
            _quick('hdmi3', 'HDMI 3', Icons.settings_input_hdmi, () => _openInput(port: 3), compact: compact),
            _quick('apk', _t('Установка APK', 'Install APK'), Icons.download, _openApk, compact: compact),
            _quick(
              'settings',
              _t('Настройки', 'Settings'),
              Icons.settings_outlined,
              () => _open(_Page.settings, content: true),
              compact: compact,
            ),
          ],
        ),
      ],
      if (tv != null && favorites.isNotEmpty)
        'channels': [
          _caption(_t('Избранные телеканалы', 'Favorite channels')),
          const SizedBox(height: 8),
          _homeRow(
            'favorites-tv',
            favorites.map((channel) => channel.id).toList(),
            (_, index) => _homeChannel(tv, favorites[index], 'pinned-tv', favorite: true),
          ),
        ],
    };
    return ListView(
      controller: _controller(_Page.home),
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        for (final section in settings.homeOrder)
          if (!settings.hiddenSections.contains(section) && blocks.containsKey(section)) ...[
            ...blocks[section]!,
            SizedBox(height: compact ? 12 : 24),
          ],
      ],
    );
  }

  Widget _homeRow(String key, List<String> ids, IndexedWidgetBuilder card) => SizedBox(
    height: _compactLayout(_workspace) ? 80 : 100,
    child: ListView.builder(
      key: PageStorageKey(key),
      scrollDirection: Axis.horizontal,
      itemCount: ids.length,
      itemExtent: 152,
      findChildIndexCallback: (key) {
        final index = ids.indexOf((key as ValueKey<String>).value);
        return index < 0 ? null : index;
      },
      itemBuilder: (context, index) => Padding(
        key: ValueKey(ids[index]),
        padding: const EdgeInsetsDirectional.only(end: 10),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
            final rtl = Directionality.of(context) == TextDirection.rtl;
            final previous = rtl ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft;
            final next = rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight;
            return (index == 0 && event.logicalKey == previous) ||
                    (index == ids.length - 1 && event.logicalKey == next)
                ? KeyEventResult.handled
                : KeyEventResult.ignored;
          },
          child: card(context, index),
        ),
      ),
    ),
  );

  Widget _homeChannel(IptvLibrary tv, IptvChannel channel, String group, {bool favorite = false}) {
    final id = '$group-${channel.id}';
    final key = (_Page.home, id);
    final source = switch (channel.nativeSource) {
      TvSource.yaos => favorite ? 'YaOS' : _t('Открыт в YaOS', 'Opened in YaOS'),
      TvSource.antenna => _t('Антенна', 'Antenna'),
      _ => 'IPTV',
    };
    return ChannelTile(
      key: ValueKey(key),
      channel: channel,
      favorite: favorite,
      source: source,
      showGuide: false,
      focusNode: _node(key),
      onFocusChange: (focused) {
        if (focused) {
          _rememberFocus(key);
          setState(() => _homeGuide = (key: key, channel: channel));
        } else if (_homeGuide?.key == key) {
          setState(() => _homeGuide = null);
        }
      },
      t: _t,
      loadBroadcast: channel.nativeSource == null ? null : (id) => tv.broadcastDetails(id, includeGuide: false),
      onOpen: () => _playChannel(tv, channel),
      onFavorite: () => tv.toggleFavorite(channel),
    );
  }

  Widget _applications(Iterable<App> apps, bool loaded, SettingsService settings, Set<String> pinnedApps) {
    final shown = apps.toList();
    if (settings.alphabeticalOrder) {
      shown.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return ListView(
      controller: _controller(_Page.apps),
      padding: EdgeInsets.zero,
      children: [
        _caption(_t('Все приложения', 'All applications')),
        const SizedBox(height: 14),
        if (shown.isEmpty)
          Text(
            loaded
                ? _t('Приложений пока нет', 'No applications yet')
                : _t('Загрузка приложений…', 'Loading applications…'),
          )
        else
          _grid(shown, settings, 'all', pinnedApps),
      ],
    );
  }

  Widget _caption(String value) => Text(
    value.toUpperCase(),
    style: TextStyle(letterSpacing: 1.35, color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 15),
  );

  Widget _grid(
    List<App> apps,
    SettingsService settings,
    String group,
    Set<String> pinnedApps, {
    bool compact = false,
  }) => GridView.builder(
    shrinkWrap: true,
    padding: EdgeInsets.zero,
    physics: const NeverScrollableScrollPhysics(),
    itemCount: apps.length,
    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: settings.columns,
      crossAxisSpacing: 10,
      mainAxisSpacing: 12,
      mainAxisExtent: compact ? (settings.largeTiles ? 100 : 94) : (settings.largeTiles ? 158 : 142),
    ),
    itemBuilder: (_, index) => _appCard(apps[index], settings, group, pinnedApps),
  );

  Widget _appCard(App app, SettingsService settings, String group, Set<String> pinnedApps) {
    final isFavorite = pinnedApps.contains(app.packageName);
    const palette = [Color(0xffa32536), Color(0xffa64e1d), Color(0xff234976), Color(0xff235749), Color(0xff514676)];
    return _control(
      '$group-${app.packageName}',
      () => _launch(app.packageName),
      onLongPress: () => _appMenu(app, isFavorite),
      builder: (context, focused) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: focused ? Border.all(color: Theme.of(context).colorScheme.onSurface, width: 3) : null,
                ),
                child: ColoredBox(
                  color: switch (settings.tileStyle) {
                    'neutral' => const Color(0xff394250),
                    'blue' => const Color(0xff234976),
                    _ => palette[app.packageName.codeUnits.fold(0, (sum, value) => sum + value) % palette.length],
                  },
                  child: _art(app),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            isFavorite ? '★ ${app.name}' : app.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _art(App app) {
    Widget icon() => !_paintImages || app.icon == null
        ? const Icon(Icons.apps, size: 42, color: Colors.white)
        : Image.memory(
            app.icon!,
            cacheWidth: 112,
            width: 56,
            height: 56,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Icon(Icons.apps, size: 42, color: Colors.white),
          );
    final banner = app.banner;
    if (!_paintImages || banner == null || app.sideloaded) return Center(child: icon());
    return SizedBox.expand(
      child: Image.memory(
        banner,
        cacheWidth: 384,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Center(child: icon()),
      ),
    );
  }

  Widget _quick(String key, String label, IconData icon, VoidCallback action, {bool compact = false}) => Expanded(
    child: Padding(
      padding: EdgeInsets.only(right: key == 'settings' ? 0 : 10),
      child: _button(key, label, icon, action, compact: compact),
    ),
  );

  Widget _button(String key, String label, IconData icon, VoidCallback action, {bool compact = false}) => _control(
    key,
    action,
    builder: (context, focused) => SizedBox(
      height: compact ? 64 : 103,
      child: _surface(
        focused: focused,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: compact ? 26 : 32),
            SizedBox(height: compact ? 7 : 11),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, softWrap: false)),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _control(
    String id,
    VoidCallback action, {
    required Widget Function(BuildContext, bool) builder,
    VoidCallback? onLongPress,
  }) {
    final key = (_page, id);
    return TvButton(
      key: ValueKey(key),
      node: _node(key),
      onPressed: action,
      onLongPress: onLongPress,
      onFocus: () => _rememberFocus(key),
      builder: builder,
    );
  }

  void _rememberFocus((_Page, String) key) {
    _lastFocused[key.$1] = key;
    unawaited(_workspace.saveWorkspaceFocus(key.$1.name, key.$2));
  }

  Widget _surface({required bool focused, Color? fill, required Widget child}) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: fill ?? colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: focused ? (fill == null ? colors.primary : Colors.white) : Colors.transparent,
          width: 3,
        ),
      ),
      child: Center(child: child),
    );
  }

  bool get _english => context.read<SettingsService>().interfaceLanguage == 'en';

  bool _inputPending = false;

  void _openSources() => _dialog((_) => SourcesDialog(english: _english));

  Future<void> _openInput({int? port, bool digital = false}) async {
    if (_inputPending) return;
    _inputPending = true;
    const system = PlatformSystem();
    try {
      final input = (await system.inputs())
          .where((input) => digital ? input.isDigitalTuner : input.matchesHdmi(port!))
          .firstOrNull;
      final outcome = input == null ? 'unavailable' : await system.openInput(input.id);
      if (outcome != 'unavailable' && outcome != 'unsupported') return;
      if (!mounted) return;
      await _dialog((_) => SourcesDialog(english: _english, preferredHdmi: port, preferDigital: digital));
    } on PlatformException {
      if (mounted) await _dialog((_) => SourcesDialog(english: _english, preferredHdmi: port, preferDigital: digital));
    } finally {
      _inputPending = false;
    }
  }

  Future<void> _playChannel(IptvLibrary iptv, IptvChannel channel) async {
    try {
      await iptv.play(channel, _english);
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_t('Плеер не открылся.', 'Could not open playback.'))));
      }
    }
  }

  void _openApk() =>
      _dialog((_) => ApkDialog(english: _english, onInstalled: context.read<AppsService>().refreshApplications));

  Widget _section(String ru, String en) =>
      Padding(padding: const EdgeInsets.only(top: 14, bottom: 10), child: _caption(_t(ru, en)));

  Widget _settings(SettingsService settings) => ListView(
    controller: _controller(_Page.settings),
    padding: const EdgeInsets.only(bottom: 12),
    children: [
      _section('Оформление', 'Appearance'),
      _option(
        'theme',
        _t('Тема', 'Theme'),
        settings.darkTheme ? _t('Тёмная', 'Dark') : _t('Светлая', 'Light'),
        () => settings.setDarkTheme(!settings.darkTheme),
      ),
      _option(
        'font',
        _t('Размер шрифта', 'Font size'),
        '${settings.textPercent}%',
        () => _chooseInt(
          _t('Размер шрифта', 'Font size'),
          [90, 100, 110, 125, 140],
          (n) => '$n%',
          settings.setTextPercent,
        ),
      ),
      _option(
        'overscan',
        _t('Отступы экрана', 'Screen margins'),
        '${settings.overscan}',
        () => _chooseInt(_t('Отступы экрана', 'Screen margins'), [0, 12, 24, 36], (n) => '$n', settings.setOverscan),
      ),
      _option(
        'tile-style',
        _t('Оформление плиток', 'Tile appearance'),
        _tileStyle(settings.tileStyle),
        () => _chooseTileStyle(settings),
      ),
      _option(
        'language',
        _t('Язык интерфейса', 'Interface language'),
        settings.interfaceLanguage == 'ru' ? 'Русский' : 'English',
        () => settings.setInterfaceLanguage(settings.interfaceLanguage == 'ru' ? 'en' : 'ru'),
      ),
      _option(
        'wallpaper-active',
        _t('Свои обои', 'Custom wallpaper'),
        settings.useCustomWallpaper ? _t('Вкл.', 'On') : _t('Выкл.', 'Off'),
        () => settings.setUseCustomWallpaper(!settings.useCustomWallpaper),
      ),
      _option(
        'wallpaper',
        _t('Выбрать обои', 'Choose wallpaper'),
        '',
        () => _dialog((_) => const SettingsPanel(initialRoute: WallpaperPanelPage.routeName)),
      ),
      _section('Главный экран', 'Home screen'),
      _option(
        'home-blocks',
        _t('Порядок и видимость блоков', 'Section order and visibility'),
        '',
        () => _homeSections(settings),
      ),
      _section('Приложения', 'Applications'),
      _option('columns', _t('Столбцы сетки', 'Grid columns'), '${settings.columns}', () => _chooseColumns(settings)),
      _option(
        'tile-size',
        _t('Размер плиток', 'Tile size'),
        settings.largeTiles ? _t('Крупный', 'Large') : _t('Обычный', 'Standard'),
        () => settings.setLargeTiles(!settings.largeTiles),
      ),
      _option(
        'sort',
        _t('Порядок приложений', 'App order'),
        settings.alphabeticalOrder ? _t('По алфавиту', 'Alphabetical') : _t('По категориям', 'By category'),
        () => settings.setAlphabeticalOrder(!settings.alphabeticalOrder),
      ),
      _option(
        'categories',
        _t('Управление категориями', 'Manage categories'),
        '',
        () => _dialog((_) => const SettingsPanel(initialRoute: CategoriesPanelPage.routeName)),
      ),
      _section('Телевидение', 'Television'),
      _option('sources', _t('Источники сигнала', 'TV inputs'), '', _openSources),
      _option('digital', _t('Эфирное ТВ', 'Digital terrestrial TV'), '', () => _openInput(digital: true)),
      if (widget.iptv case final tv?)
        _option(
          'iptv-sources',
          _t('Источники IPTV', 'IPTV sources'),
          '',
          () => _dialog((_) => IptvSourcesDialog(library: tv, english: _english)),
        ),
      if (widget.iptv case final tv?)
        _option(
          'iptv-parental',
          _t('Родительский контроль IPTV', 'IPTV parental controls'),
          tv.parental.enabled ? _t('Вкл.', 'On') : _t('Выкл.', 'Off'),
          () => _dialog((_) => ParentalDialog(library: tv, english: _english)),
        ),
      _section('VPN', 'VPN'),
      _option('vpn-settings', _t('Настройки VPN Android', 'Android VPN settings'), '', () async {
        if (await const PlatformSystem().vpnSettings() || !mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t('Настройки VPN недоступны.', 'VPN settings are unavailable.'))),
        );
      }),
      _section('Магазин приложений', 'App Store'),
      _option(
        'store-provider',
        _t('Предпочитаемый магазин', 'Preferred store'),
        _storeName(settings.storePreference),
        () => _chooseStore(settings),
      ),
      _section('Системные функции', 'System functions'),
      _option(
        'home-control',
        _t('Основной лаунчер', 'Default launcher'),
        '',
        () => _dialog((_) => HomeControlDialog(english: _english)),
      ),
      _option('apk', _t('APK с USB или из памяти', 'APK from USB or storage'), '', _openApk),
      _option(
        'system',
        _t('Настройки Android', 'Android settings'),
        '',
        () => context.read<AppsService>().openSettings(),
      ),
      _section('Экранная заставка', 'Screen saver'),
      _option(
        'ambient',
        _t('Настройки заставки', 'Screen saver settings'),
        '',
        () => _dialog((_) => AmbientDialog(english: _english)),
      ),
      _section('Производительность', 'Performance'),
      _option(
        'animation',
        _t('Декоративные анимации', 'Decorative animations'),
        settings.appHighlightAnimationEnabled ? _t('Вкл.', 'On') : _t('Выкл.', 'Off'),
        () => settings.setAppHighlightAnimationEnabled(!settings.appHighlightAnimationEnabled),
      ),
      if (widget.setupBuilder != null) ...[
        _section('Мастер первоначальной настройки', 'First run setup'),
        _option('setup', _t('Открыть мастер', 'Open setup'), '', () => _dialog(widget.setupBuilder!)),
      ],
      _section('Об устройстве', 'About device'),
      _option('about', _t('О приложении', 'About'), '', () async {
        final info = await PackageInfo.fromPlatform();
        if (mounted) await _dialog((_) => FLauncherAboutDialog(packageInfo: info));
      }),
    ],
  );

  String _storeName(String value) => switch (value) {
    'play' => 'Google Play',
    'aurora' => 'Aurora Store',
    _ => _t('Автоматически', 'Automatic'),
  };

  Future<void> _chooseStore(SettingsService settings) async {
    final store = await _dialog<String>(
      (context) => SimpleDialog(
        title: Text(_t('Предпочитаемый магазин', 'Preferred store')),
        children: [
          for (final store in ['auto', 'play', 'aurora'])
            TvFocusRegion(
              child: SimpleDialogOption(onPressed: () => Navigator.pop(context, store), child: Text(_storeName(store))),
            ),
        ],
      ),
    );
    if (store != null) await settings.setStorePreference(store);
  }

  String _tileStyle(String value) => switch (value) {
    'neutral' => _t('Нейтральное', 'Neutral'),
    'blue' => _t('Синий акцент', 'Blue accent'),
    _ => _t('Разноцветное', 'Colorful'),
  };

  Future<void> _chooseTileStyle(SettingsService settings) async {
    final style = await _dialog<String>(
      (context) => SimpleDialog(
        title: Text(_t('Оформление плиток', 'Tile appearance')),
        children: [
          for (final style in ['color', 'neutral', 'blue'])
            TvFocusRegion(
              child: SimpleDialogOption(onPressed: () => Navigator.pop(context, style), child: Text(_tileStyle(style))),
            ),
        ],
      ),
    );
    if (style != null) await settings.setTileStyle(style);
  }

  Future<void> _chooseInt(
    String title,
    List<int> choices,
    String Function(int) label,
    Future<void> Function(int) apply,
  ) async {
    final picked = await _dialog<int>(
      (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final value in choices)
            TvFocusRegion(
              child: SimpleDialogOption(onPressed: () => Navigator.pop(context, value), child: Text(label(value))),
            ),
        ],
      ),
    );
    if (picked != null) await apply(picked);
  }

  Future<void> _homeSections(SettingsService settings) => _dialog<void>(
    (context) => ListenableBuilder(
      listenable: settings,
      builder: (context, _) => AlertDialog(
        title: Text(_t('Блоки главного экрана', 'Home sections')),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, id) in settings.homeOrder.indexed)
                Row(
                  key: ValueKey(id),
                  children: [
                    Expanded(
                      child: Text(switch (id) {
                        'featured' => _t('Избранные приложения', 'Favorite apps'),
                        'recentTv' => _t('Недавние телеканалы', 'Recent channels'),
                        'quick' => _t('Быстрый доступ', 'Quick access'),
                        'channels' => _t('Избранные телеканалы', 'Favorite channels'),
                        _ => _t('Недавно запущенные', 'Recently opened'),
                      }),
                    ),
                    IconButton(
                      tooltip: _t('Выше', 'Move up'),
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: index <= SettingsService.historySections.length
                          ? null
                          : () => settings.moveHomeSection(id, -1),
                    ),
                    IconButton(
                      tooltip: _t('Ниже', 'Move down'),
                      icon: const Icon(Icons.arrow_downward),
                      onPressed:
                          index < SettingsService.historySections.length || index == settings.homeOrder.length - 1
                          ? null
                          : () => settings.moveHomeSection(id, 1),
                    ),
                    Switch(
                      value: !settings.hiddenSections.contains(id),
                      onChanged: (_) => settings.toggleHomeSection(id),
                    ),
                  ],
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(_t('Готово', 'Done')))],
      ),
    ),
  );

  Widget _option(String id, String label, String value, VoidCallback action) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: _control(
      id,
      action,
      builder: (context, focused) => _surface(
        focused: focused,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              if (value.isNotEmpty) Text(value),
              const SizedBox(width: 5),
              const Icon(Icons.chevron_right, size: 19),
            ],
          ),
        ),
      ),
    ),
  );

  Future<T?> _dialog<T>(WidgetBuilder builder) => showDialog<T>(
    context: context,
    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    builder: builder,
  );

  Future<void> _chooseColumns(SettingsService settings) async {
    final chosen = await _dialog<int>(
      (context) => SimpleDialog(
        title: Text(_t('Столбцы сетки', 'Grid columns')),
        children: [
          for (var count = 3; count <= 8; count++)
            TvFocusRegion(
              child: SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(count),
                child: Text(count == settings.columns ? '✓ $count' : '$count'),
              ),
            ),
        ],
      ),
    );
    if (chosen != null) await settings.setColumns(chosen);
  }

  Future<void> _appMenu(App app, bool favorite) async {
    final action = await _dialog<String>(
      (context) => SimpleDialog(
        title: Text(app.name),
        children: [
          TvFocusRegion(
            child: SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop('favorite'),
              child: Text(
                favorite ? _t('Убрать из избранного', 'Remove from favorites') : _t('В избранное', 'Add to favorites'),
              ),
            ),
          ),
          if (app.icon != null)
            TvFocusRegion(
              child: SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop('info'),
                child: Text(_t('Карточка приложения', 'Application details')),
              ),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'favorite') {
      final settings = context.read<SettingsService>();
      await settings.toggleFavorite(
        app.packageName,
        implicit: favorite && !settings.favoritePackages.contains(app.packageName),
      );
    }
    if (action == 'info') {
      await _dialog((_) => ApplicationInfoPanel(category: null, application: app));
    }
  }

  Future<void> _launch(String packageName) async {
    final opened = await widget.platform.launchPackage(packageName);
    if (!mounted) return;
    if (opened) {
      await context.read<SettingsService>().recordLaunch(packageName);
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_t('Не удалось открыть приложение', 'Could not open the application'))));
    }
  }
}

class _BackIntent extends Intent {
  const _BackIntent();
}
