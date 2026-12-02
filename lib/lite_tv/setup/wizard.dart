import 'package:flauncher/lite_tv/tv_focus.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flutter/material.dart';

import '../iptv/library.dart';
import '../iptv/page.dart';
import '../sections/store_page.dart';
import '../system/platform_system.dart';
import '../system/system_dialogs.dart';
import 'dependencies.dart';

class SetupEntry extends StatefulWidget {
  const SetupEntry({
    super.key,
    required this.manager,
    required this.builder,
    required this.child,
    required this.english,
  });
  final DependencyManager manager;
  final WidgetBuilder builder;
  final Widget child;
  final bool english;

  @override
  State<SetupEntry> createState() => _SetupEntryState();
}

class _SetupEntryState extends State<SetupEntry> {
  @override
  void initState() {
    super.initState();
    final manager = widget.manager;
    final fullSetup = manager.showOnLaunch;
    if (!fullSetup && !manager.showHomeIntro) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
        builder: fullSetup ? widget.builder : (_) => HomeControlDialog(english: widget.english),
      );
      await manager.dismissHomeIntro();
      if (fullSetup) await manager.dismissOnLaunch();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SetupWizard extends StatefulWidget {
  const SetupWizard({
    super.key,
    required this.manager,
    required this.iptv,
    required this.settings,
    required this.english,
    required this.onInstalled,
    required this.launch,
  });

  final DependencyManager manager;
  final IptvLibrary iptv;
  final SettingsService settings;
  final bool english;
  final Future<void> Function() onInstalled;
  final Future<bool> Function(String package) launch;

  @override
  State<SetupWizard> createState() => _SetupWizardState();
}

class _SetupWizardState extends State<SetupWizard> with WidgetsBindingObserver {
  late int _step = widget.manager.step;
  late Future<DependencyReport> _report = widget.manager.report();
  String? _message;
  bool _busy = false;
  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  void _refresh() {
    if (mounted) setState(() => _report = widget.manager.report());
  }

  Future<void> _go(int next) async {
    await widget.manager.saveStep(next);
    if (mounted) {
      setState(() {
        _step = next;
        _message = null;
      });
    }
  }

  Future<void> _finish() async {
    await widget.manager.dismissOnLaunch();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _action(Future<bool> result, String failed) async {
    bool opened;
    try {
      opened = await result;
    } on Exception {
      opened = false;
    }
    if (!mounted) return;
    setState(() => _message = opened ? null : failed);
  }

  Future<void> _install(Dependency dependency, DependencyReport before) async {
    if (_busy) return;
    setState(() => _busy = true);
    final started = DateTime.now().millisecondsSinceEpoch;
    try {
      await showDialog<void>(
        context: context,
        animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
        builder: (_) => ApkDialog(
          english: widget.english,
          obtain: () => widget.manager.download(dependency),
          obtainLabel: t('Загрузить', 'Download') + ' ' + dependency.title + ' · ' + _size(dependency.bytes),
          onInstalled: () async {
            await widget.onInstalled();
            await widget.manager.record(dependency, before, started);
            _refresh();
          },
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
      _refresh();
    }
  }

  String _size(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1) + ' ' + t('МиБ', 'MiB');

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _status(DependencyReport report, String label, String package) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(label + ' · ' + (report.packages[package]?.version ?? t('пакет не найден', 'package absent'))),
  );

  Widget _launch(String label, String package) => OutlinedButton(
    onPressed: () => _action(widget.launch(package), t('Приложение не открылось.', 'The app did not open.')),
    child: Text(t('Открыть', 'Open') + ' ' + label),
  );

  Widget _dependency(Dependency dep, DependencyReport report) {
    final supported =
        report.api >= 23 && report.abis.any(const ['arm64-v8a', 'armeabi-v7a', 'x86', 'x86_64'].contains);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _status(report, dep.title, dep.package),
        if (report.packages.containsKey(dep.package))
          _launch(dep.title, dep.package)
        else if (!supported)
          Text(
            t(
              'Нет совместимой сборки для этого Android или ABI.',
              'No compatible build for this Android version or ABI.',
            ),
          )
        else if (report.freeBytes < dep.bytes * 2)
          Text(
            t(
              'Освободите место для загрузки и копии Android.',
              'Free storage for the download and Android staging copy.',
            ),
          )
        else
          FilledButton(
            onPressed: _busy ? null : () => _install(dep, report),
            child: Text(t('Установить', 'Install') + ' ' + dep.title + ' · ' + _size(dep.bytes)),
          ),
      ],
    );
  }

  List<Widget> _content(DependencyReport report) => switch (_step) {
    1 => [
      _heading(t('Устройство', 'Device')),
      Text(report.model),
      Text('Android API ' + report.api.toString() + ' · ' + report.abis.join(', ')),
      Text(t('Свободно', 'Available') + ' · ' + _size(report.freeBytes)),
      const SizedBox(height: 8),
      Text(
        t(
          'Можно использовать лаунчер офлайн и закончить настройку позже.',
          'You can use the launcher offline and finish setup later.',
        ),
      ),
    ],
    2 => [
      _heading(t('Магазин и системные компоненты', 'Store and system components')),
      _status(report, 'Google Play', StoreProvider.play.package),
      _status(report, 'Google Play services', 'com.google.android.gms'),
      _status(report, 'Google Services Framework', 'com.google.android.gsf'),
      if (report.packages.containsKey('com.google.android.gsf.login'))
        _status(report, 'Google Account Manager', 'com.google.android.gsf.login'),
      Text(
        t(
          'Проверьте сертификацию Play Protect в Google Play. Установка GMS требует официального канала для этой прошивки.',
          'Check Play Protect certification in Google Play. GMS requires an official channel for this firmware.',
        ),
      ),
      Wrap(
        spacing: 8,
        children: [
          if (report.packages.containsKey(StoreProvider.play.package))
            _launch('Google Play', StoreProvider.play.package),
          OutlinedButton(
            onPressed: () => _action(
              widget.manager.systemUpdates(),
              t('Сведения об Android недоступны.', 'Android device information is unavailable.'),
            ),
            child: Text(t('Сведения об Android', 'About Android')),
          ),
        ],
      ),
      _dependency(Dependency.aurora, report),
      TextButton(
        onPressed: () => _nested((_) => ApkDialog(english: widget.english, onInstalled: widget.onInstalled)),
        child: Text(t('Выбрать локальный APK', 'Select a local APK')),
      ),
    ],
    3 => [
      _heading(t('VPN', 'VPN')),
      Text(t('Подключите установленный VPN через Android.', 'Connect an installed VPN through Android.')),
      const SizedBox(height: 8),
      TextButton(
        onPressed: () => _action(
          const PlatformSystem().vpnSettings(),
          t('Настройки VPN недоступны.', 'VPN settings are unavailable.'),
        ),
        child: Text(t('Настройки VPN Android', 'Android VPN settings')),
      ),
    ],
    4 => [
      _heading(t('Телевидение', 'Television')),
      ListenableBuilder(
        listenable: widget.iptv,
        builder: (_, _) =>
            Text(t('Каналов в каталоге', 'Channels in catalog') + ' · ' + widget.iptv.channels.length.toString()),
      ),
      OutlinedButton(
        onPressed: () => showDialog<void>(
          context: context,
          animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
          builder: (_) => IptvSourcesDialog(library: widget.iptv, english: widget.english),
        ),
        child: Text(t('Настроить источники IPTV', 'Configure IPTV sources')),
      ),
      for (final entry in widget.manager.journal.entries)
        if (report.packages[entry.key.package]?.updated == entry.value.updated)
          OutlinedButton(
            onPressed: () => _action(
              widget.manager.remove(entry.key, entry.value),
              t('Пакет изменился или удаление недоступно.', 'The package changed or cannot be removed.'),
            ),
            child: Text(
              t('Удалить установленный мастером пакет', 'Uninstall package added by setup') + ' · ' + entry.key.title,
            ),
          ),
    ],
    _ => [
      _heading(t('Оформление и производительность', 'Appearance and performance')),
      ListenableBuilder(
        listenable: widget.settings,
        builder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TvFocusRegion(
              child: SwitchListTile(
                title: Text(t('Тёмная тема', 'Dark theme')),
                value: widget.settings.darkTheme,
                onChanged: widget.settings.setDarkTheme,
              ),
            ),
            ListTile(
              title: Text(t('Столбцы сетки', 'Grid columns')),
              trailing: TvFocusRegion(
                child: DropdownButton<int>(
                  value: widget.settings.columns,
                  onChanged: (count) {
                    if (count != null) widget.settings.setColumns(count);
                  },
                  items: [for (var i = 3; i <= 8; i++) DropdownMenuItem(value: i, child: Text('$i'))],
                ),
              ),
            ),
            TvFocusRegion(
              child: SwitchListTile(
                title: Text(t('Декоративные анимации', 'Decorative animations')),
                value: widget.settings.appHighlightAnimationEnabled,
                onChanged: widget.settings.setAppHighlightAnimationEnabled,
              ),
            ),
          ],
        ),
      ),
    ],
  };

  Future<void> _nested(WidgetBuilder builder) => showDialog<void>(
    context: context,
    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    builder: builder,
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('Первоначальная настройка', 'First run setup') + ' · ' + (_step + 1).toString() + '/6'),
    content: SizedBox(
      width: 570,
      child: _step == 0
          ? SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _heading(t('Основной лаунчер', 'Default launcher')),
                  HomeControlPanel(english: widget.english),
                ],
              ),
            )
          : FutureBuilder<DependencyReport>(
              future: _report,
              builder: (_, snapshot) => SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (snapshot.data case final report?)
                      ..._content(report)
                    else
                      Text(
                        snapshot.hasError
                            ? t(
                                'Не удалось прочитать сведения. Можно продолжить.',
                                'Device information could not be read. Setup can continue.',
                              )
                            : t('Чтение сведений…', 'Reading device information…'),
                      ),
                    if (_message case final message?) Text(message),
                  ],
                ),
              ),
            ),
    ),
    actions: [
      TextButton(style: homeFocusStyle(context), onPressed: _finish, child: Text(t('Позже', 'Later'))),
      if (_step > 0)
        TextButton(style: homeFocusStyle(context), onPressed: () => _go(0), child: Text(t('Сначала', 'Start over'))),
      if (_step > 0)
        TextButton(style: homeFocusStyle(context), onPressed: () => _go(_step - 1), child: Text(t('Назад', 'Back'))),
      FilledButton(
        style: homeFocusStyle(context),
        autofocus: _step != 0,
        onPressed: _step == 5 ? _finish : () => _go(_step + 1),
        child: Text(
          _step == 5
              ? t('Готово', 'Done')
              : _step == 0
              ? t('Продолжить без назначения', 'Continue without assigning')
              : t('Далее', 'Next'),
        ),
      ),
    ],
  );
}
