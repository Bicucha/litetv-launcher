import 'dart:async';

import '../ambient/dialog.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tv_focus.dart';
import 'platform_system.dart';

ButtonStyle homeFocusStyle(BuildContext context) => tvFocusStyle(Theme.of(context).colorScheme);

class HomeControlDialog extends StatelessWidget {
  const HomeControlDialog({super.key, required this.english, this.system = const PlatformSystem()});

  final bool english;
  final PlatformSystem system;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(english ? 'Default launcher' : 'Основной лаунчер'),
    content: SizedBox(
      width: 540,
      child: SingleChildScrollView(
        child: HomeControlPanel(english: english, system: system),
      ),
    ),
    actions: [
      TextButton(
        style: homeFocusStyle(context),
        onPressed: () => Navigator.pop(context),
        child: Text(english ? 'Close' : 'Закрыть'),
      ),
    ],
  );
}

class HomeControlPanel extends StatefulWidget {
  const HomeControlPanel({super.key, required this.english, this.system = const PlatformSystem()});
  final bool english;
  final PlatformSystem system;

  @override
  State<HomeControlPanel> createState() => _HomeControlPanelState();
}

class _HomeControlPanelState extends State<HomeControlPanel> {
  late Future<DeviceReport> _report;
  late final AppLifecycleListener _lifecycle;
  String? _message;
  bool _pending = false;

  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void initState() {
    super.initState();
    _report = widget.system.report();
    _lifecycle = AppLifecycleListener(onResume: _reload);
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _message = null;
      _report = widget.system.report();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    if (_pending) return;
    _pending = true;
    var result = 'unsupported';
    try {
      result = await widget.system.requestHome();
    } on PlatformException {
      result = 'unsupported';
    } finally {
      _pending = false;
    }
    if (!mounted) return;
    setState(() {
      _message = switch (result) {
        'selected' => t('Android назначил LiteTV обработчиком HOME.', 'Android selected LiteTV as its HOME handler.'),
        'unchanged' => t(
          'LiteTV не стала обработчиком HOME. Можно повторить выбор или пропустить.',
          'LiteTV is not the HOME handler. Retry or skip.',
        ),
        'save_failed' => t('Не удалось сохранить прежний экран.', 'Could not save the previous home.'),
        _ => t(
          'На этой прошивке выбор домашнего экрана недоступен.',
          'The home chooser is unavailable on this firmware.',
        ),
      };
      _report = widget.system.report();
    });
  }

  Future<void> _open(Future<bool> Function() action) async {
    if (await action() || !mounted) return;
    setState(() => _message = t('Системное действие недоступно.', 'The system action is unavailable.'));
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DeviceReport>(
    future: _report,
    builder: (context, snapshot) {
      final info = snapshot.data;
      final status = switch (info) {
        DeviceReport(isHome: true) => t(
          'LiteTV — основной лаунчер Android.',
          'LiteTV is the Android default launcher.',
        ),
        DeviceReport(homeComponent: final component?) =>
          t('LiteTV работает как обычное приложение. HOME открывает ', 'LiteTV runs as a regular app. HOME opens ') +
              component,
        DeviceReport() => t(
          'У Android нет подтверждённого обработчика HOME.',
          'Android has no confirmed HOME handler.',
        ),
        _ when snapshot.hasError => t('Статус HOME недоступен.', 'HOME status unavailable.'),
        _ => t('Проверяем, какое приложение открывает HOME…', 'Checking which app handles HOME…'),
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(status, style: Theme.of(context).textTheme.titleMedium),
          if (info?.previousHomeComponent case final previous?)
            Text(t('Прежний лаунчер', 'Previous launcher') + ' · ' + previous),
          if (_message case final message?) Text(message),
          const SizedBox(height: 10),
          FilledButton(
            style: homeFocusStyle(context),
            autofocus: true,
            onPressed: _request,
            child: Text(t('Назначить LiteTV основным', 'Set LiteTV as default')),
          ),
          OutlinedButton(
            style: homeFocusStyle(context),
            onPressed: () => _open(widget.system.homeSettings),
            child: Text(t('Выбрать или восстановить HOME', 'Choose or restore HOME')),
          ),
          if (info?.previousHomeComponent != null)
            OutlinedButton(
              style: homeFocusStyle(context),
              onPressed: () => _open(widget.system.previousHome),
              child: Text(t('Открыть прежний лаунчер', 'Open previous launcher')),
            ),
          TextButton(
            style: homeFocusStyle(context),
            onPressed: _reload,
            child: Text(t('Проверить обработчик HOME', 'Check HOME handler')),
          ),
        ],
      );
    },
  );
}

class SourcesDialog extends StatefulWidget {
  const SourcesDialog({
    super.key,
    required this.english,
    this.preferredHdmi,
    this.preferDigital = false,
    this.system = const PlatformSystem(),
  });

  final bool english;
  final int? preferredHdmi;
  final bool preferDigital;
  final PlatformSystem system;

  @override
  State<SourcesDialog> createState() => _SourcesDialogState();
}

class _SourcesDialogState extends State<SourcesDialog> {
  late final Future<List<SignalInput>> _inputs = widget.system.inputs();
  late final Future<bool> _yaosAvailable = widget.system.hasYaosTv().onError((_, _) => false);
  String? _message;
  bool _pending = false;
  String t(String ru, String en) => widget.english ? en : ru;

  Future<void> _open([SignalInput? input]) async {
    if (_pending) return;
    _pending = true;
    try {
      final state = await (input == null ? widget.system.sourceMenu() : widget.system.openInput(input.id));
      if (!mounted) return;
      if (state == 'tuner_requested' || state == 'closed' || state == 'menu' || state == 'tv_app') {
        Navigator.pop(context);
      } else {
        setState(
          () => _message = input == null
              ? t('Штатное меню недоступно на этой прошивке.', 'The firmware did not expose its input menu.')
              : t(
                  'Прямой запуск входа недоступен. Выберите его в штатном меню.',
                  'Direct input selection failed. Select it in the system menu.',
                ),
        );
      }
    } on PlatformException {
      if (mounted) setState(() => _message = t('Android не открыл источник.', 'Android could not open the input.'));
    } finally {
      _pending = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('Источники сигнала', 'TV inputs')),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: FutureBuilder<List<SignalInput>>(
          future: _inputs,
          builder: (context, snapshot) {
            final inputs = snapshot.data ?? const [];
            final preferred = widget.preferredHdmi;
            final requested = widget.preferDigital || preferred != null;
            final target = inputs
                .where(
                  (input) =>
                      widget.preferDigital ? input.isDigitalTuner : preferred != null && input.matchesHdmi(preferred),
                )
                .firstOrNull;
            final active = target ?? (requested ? null : inputs.firstOrNull);
            final title = widget.preferDigital ? t('Цифровой тюнер', 'Digital tuner') : 'HDMI $preferred';
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (requested)
                  Text(
                    t('Прямой выбор недоступен', 'Direct selection unavailable') +
                        ' · $title. ' +
                        t('Выберите вход в штатном меню.', 'Select the input in the system menu.'),
                  ),
                if (snapshot.connectionState == ConnectionState.waiting)
                  Text(t('Чтение входов…', 'Reading TV inputs…'))
                else if (inputs.isEmpty)
                  Text(
                    t('Android не сообщает о доступных HDMI или тюнерах.', 'Android reports no HDMI inputs or tuners.'),
                  ),
                for (final input in inputs)
                  OutlinedButton.icon(
                    autofocus: input == active,
                    icon: Icon(input.kind == 'hdmi' ? Icons.settings_input_hdmi : Icons.live_tv),
                    label: Text(input.label),
                    onPressed: () => _open(input),
                  ),
                TextButton(
                  autofocus: active == null && snapshot.connectionState != ConnectionState.waiting,
                  onPressed: _open,
                  child: Text(t('Открыть штатное меню', 'Open system input menu')),
                ),
                FutureBuilder<bool>(
                  future: _yaosAvailable,
                  builder: (context, snapshot) => snapshot.data == true
                      ? TextButton(
                          onPressed: () async {
                            final opened = await widget.system.openYaosTv();
                            if (!context.mounted) return;
                            if (opened) {
                              Navigator.pop(context);
                            } else {
                              setState(() => _message = t('YaOS не открыл ТВ.', 'YaOS did not open TV.'));
                            }
                          },
                          child: Text(t('Открыть ТВ YaOS', 'Open YaOS TV player')),
                        )
                      : const SizedBox.shrink(),
                ),
                if (_message case final message?) Text(message),
              ],
            );
          },
        ),
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Закрыть', 'Close')))],
  );
}

class ApkDialog extends StatefulWidget {
  const ApkDialog({
    super.key,
    required this.english,
    this.system = const PlatformSystem(),
    this.obtain,
    this.obtainLabel,
    this.onInstalled,
  });

  final bool english;
  final PlatformSystem system;
  final Future<ApkPreview?> Function()? obtain;
  final String? obtainLabel;
  final Future<void> Function()? onInstalled;

  @override
  State<ApkDialog> createState() => _ApkDialogState();
}

class _ApkDialogState extends State<ApkDialog> {
  ApkPreview? _apk;
  String? _message;
  bool _busy = false;
  Timer? _watch;
  bool _checking = false;

  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void initState() {
    super.initState();
    unawaited(blockAmbient(true));
  }

  @override
  void dispose() {
    unawaited(blockAmbient(false));
    _watch?.cancel();
    final apk = _apk;
    if (apk != null) unawaited(widget.system.discardApk(apk.token));
    super.dispose();
  }

  Future<void> _obtain() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final next = await (widget.obtain?.call() ?? widget.system.pickApk(english: widget.english));
      if (!mounted) {
        if (next != null) await widget.system.discardApk(next.token);
        return;
      }
      if (next != null) {
        if (_apk != null) await widget.system.discardApk(_apk!.token);
        if (mounted) setState(() => _apk = next);
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _message = _explain(error.code));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install() async {
    final apk = _apk;
    if (apk == null) return;
    setState(() => _busy = true);
    try {
      if (!await widget.system.canInstallApk()) {
        final opened = await widget.system.installPermission();
        if (!mounted) return;
        setState(() {
          _busy = false;
          _message = opened
              ? t(
                  'Разреши установку из LiteTV, вернись и выбери «Установить».',
                  'Allow installs from LiteTV, then return and select Install.',
                )
              : _explain('permission');
        });
        return;
      }
      await widget.system.installApk(apk.token);
      if (!mounted) return;
      setState(() {
        _apk = null;
        _message = t(
          'Подтверди установку в системном окне Android.',
          'Confirm the installation in the Android dialog.',
        );
      });
      var checks = 0;
      _watch = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        if (_checking) return;
        _checking = true;
        try {
          final status = await widget.system.installStatus();
          if (!mounted) return;
          if (status == 'installing' && ++checks < 240) return;
          _watch?.cancel();
          setState(() {
            _message = _explain(status);
            _busy = false;
          });
          if (status == 'installed') await widget.onInstalled?.call();
        } finally {
          _checking = false;
        }
      });
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = _explain(error.code);
        });
      }
    }
  }

  String _explain(String? status) => switch (status) {
    'no_picker' => t('Устройство не предоставляет системный выбор файлов.', 'System file picker unavailable.'),
    'usb_unavailable' => t(
      'Съёмный накопитель недоступен. Подключи USB и повтори выбор.',
      'Removable storage is unavailable. Connect a USB drive and try again.',
    ),
    'storage_permission' => t('Доступ к файлам USB не выдан.', 'USB file access was not granted.'),
    'storage_settings_unavailable' => t(
      'Прошивка не открывает настройки доступа к файлам.',
      'The firmware does not expose file access settings.',
    ),
    'invalid_apk' => t('Не удалось прочитать одиночный APK.', 'A valid single APK is required.'),
    'file_too_large' => t('Размер файла превышает 1 ГиБ.', 'The APK exceeds 1 GiB.'),
    'expired_apk' => t('Выбери файл заново.', 'Select the APK again.'),
    'installed' => t('Приложение установлено.', 'Application installed.'),
    'cancelled' => t('Установка отменена.', 'Installation cancelled.'),
    'blocked' || 'permission' => t('Android не разрешил установку.', 'Android blocked the installation.'),
    'conflict' => t(
      'Конфликт с установленным приложением или его подписью.',
      'The app or signing certificate conflicts with an installed package.',
    ),
    'incompatible' => t('APK несовместим с устройством.', 'The APK is incompatible with this device.'),
    'storage' => t('Недостаточно места для установки.', 'Not enough storage.'),
    'verification_failed' => t('Подпись или контрольная сумма не совпала.', 'The signer or checksum did not match.'),
    'download_failed' => t('Не удалось загрузить официальный APK.', 'Could not download the official APK.'),
    'installing' => t(
      'Открой системное окно, чтобы завершить установку.',
      'Open the Android dialog to finish installing.',
    ),
    _ => t('Не удалось завершить операцию с APK.', 'Could not complete the APK operation.'),
  };

  @override
  Widget build(BuildContext context) {
    final apk = _apk;
    return AlertDialog(
      title: Text(t('Установка APK', 'Install APK')),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (apk != null) ...[
              Text(apk.name, style: Theme.of(context).textTheme.titleLarge),
              Text('${apk.package} · ${apk.version}'),
              Text('${(apk.bytes / 1048576).toStringAsFixed(1)} MiB'),
            ] else if (_message == null)
              Text(
                widget.obtain == null
                    ? t(
                        'Выбери одиночный APK на USB или в памяти устройства.',
                        'Choose a single APK from USB or device storage.',
                      )
                    : t(
                        'Загрузка и проверка официального APK перед установкой.',
                        'Download and verify the official APK before installation.',
                      ),
              ),
            if (_busy) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: LinearProgressIndicator()),
            if (_message != null) Text(_message!),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Закрыть', 'Close'))),
        TextButton(
          autofocus: true,
          onPressed: _busy ? null : _obtain,
          child: Text(widget.obtainLabel ?? t('Выбрать файл', 'Choose file')),
        ),
        if (apk != null) FilledButton(onPressed: _busy ? null : _install, child: Text(t('Установить', 'Install'))),
      ],
    );
  }
}
