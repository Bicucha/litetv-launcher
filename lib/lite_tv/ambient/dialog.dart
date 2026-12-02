import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tv_focus.dart';

const ambientChannel = MethodChannel('com.litetv.launcher/ambient');

Future<void> blockAmbient(bool blocked) async {
  try {
    await ambientChannel.invokeMethod<void>('block', blocked);
  } on MissingPluginException {
    // The Android module is not present in widget tests.
  }
}

class AmbientDialog extends StatefulWidget {
  const AmbientDialog({super.key, required this.english});

  final bool english;

  @override
  State<AmbientDialog> createState() => _AmbientDialogState();
}

class _AmbientDialogState extends State<AmbientDialog> {
  Map<String, dynamic>? _data;
  bool _busy = true;
  String? _message;

  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await ambientChannel.invokeMapMethod<String, dynamic>('state');
      if (mounted) setState(() => _data = data);
    } on PlatformException {
      if (mounted) setState(() => _message = t('Не удалось открыть настройки.', 'Unable to open settings.'));
    } on MissingPluginException {
      if (mounted) setState(() => _message = t('Функция доступна на Android.', 'Available on Android.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _update(String method, [Object? arguments]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final next = await ambientChannel.invokeMapMethod<String, dynamic>(method, arguments);
      if (next != null && mounted) setState(() => _data = next);
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message = t(
            'Не удалось выполнить действие. Проверьте подключение, доступность видео и свободное место.',
            'Action failed. Check the connection, video availability and free space.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _launch(String method, [String? clip]) async {
    try {
      final opened = await ambientChannel.invokeMethod<bool>(method, clip) ?? false;
      if (mounted) {
        setState(
          () => _message = opened
              ? null
              : t('Действие недоступно на этом устройстве.', 'This action is unavailable on this device.'),
        );
      }
    } on PlatformException {
      if (mounted) setState(() => _message = t('Не удалось выполнить действие.', 'Action failed.'));
    }
  }

  Future<void> _save(String key, Object value) => _update('save', {'key': key, 'value': value});

  Widget _switch(String key, String title) => TvFocusRegion(
    child: SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      value: _data?[key] == true,
      onChanged: _busy ? null : (value) => _save(key, value),
    ),
  );

  Widget _choices(String key, String heading, Map<int, String> labels) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(heading, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final option in labels.entries)
              ChoiceChip(
                label: Text(option.value),
                selected: _data?[key] == option.key,
                onSelected: _busy
                    ? null
                    : (selected) {
                        if (selected) _save(key, option.key);
                      },
              ),
          ],
        ),
      ],
    ),
  );

  Future<void> _credits(Map<Object?, Object?> clip) => showDialog<void>(
    context: context,
    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    builder: (dialog) => AlertDialog(
      title: Text(clip[widget.english ? 'en' : 'ru'] as String),
      content: Text([clip['author'], clip['license'], clip['licenseUrl']].join('\n')),
      actions: [
        TextButton(onPressed: () => _launch('source', clip['id'] as String), child: Text(t('Источник', 'Source'))),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(dialog), child: Text(t('Закрыть', 'Close'))),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final minutes = {
      for (final count in [1, 3, 5, 10, 15, 30]) count: '$count ${t('мин', 'min')}',
    };
    return AlertDialog(
      title: Text(t('Экранная заставка', 'Screen saver')),
      content: SizedBox(
        width: 670,
        child: data == null
            ? Text(_message ?? t('Загрузка…', 'Loading…'))
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FilledButton(
                      autofocus: true,
                      onPressed: _busy ? null : () => _launch('show'),
                      child: Text(t('Запустить сейчас', 'Start now')),
                    ),
                    _switch('enabled', t('Автоматический запуск', 'Start automatically')),
                    _choices('idle', t('Бездействие', 'Inactivity'), minutes),
                    _choices('interval', t('Смена видео', 'Change video'), {
                      0: t('После окончания', 'At end of video'),
                      ...minutes,
                    }),
                    _switch('shuffle', t('Случайный порядок', 'Shuffle')),
                    _choices('quality', t('Качество видео', 'Video quality'), {
                      0: t('Авто', 'Auto'),
                      480: '480p',
                      720: '720p',
                      1080: '1080p',
                    }),
                    _switch('sound', t('Звук', 'Sound')),
                    _switch('clock', t('Часы и дата', 'Clock and date')),
                    Text(t('Тематики', 'Themes'), style: Theme.of(context).textTheme.titleMedium),
                    for (final clip in (data['clips'] as List).cast<Map<Object?, Object?>>())
                      _clip(clip, (data['themes'] as List).cast<String>().toSet()),
                    const SizedBox(height: 12),
                    Text(t('Локальные видео', 'Local videos'), style: Theme.of(context).textTheme.titleMedium),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _update('import'),
                      child: Text(t('Добавить с USB или из памяти', 'Add from USB or storage')),
                    ),
                    for (final clip in (data['local'] as List).cast<Map<Object?, Object?>>())
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(clip['label'] as String, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: IconButton(
                          onPressed: _busy ? null : () => _update('remove', clip['id']),
                          tooltip: t('Удалить локальное видео', 'Remove local video'),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ),
                    _choices('cacheLimit', t('Лимит кеша', 'Cache limit'), {
                      for (final count in [32, 64, 128]) count: '$count ${t('МиБ', 'MiB')}',
                    }),
                    OutlinedButton(
                      onPressed: _busy || data['cachedBytes'] == 0 ? null : () => _update('clearCache'),
                      child: Text(t('Очистить кеш', 'Clear cache')),
                    ),
                    Text('${t('В кеше', 'Cached')} ${((data['cachedBytes'] as num) / 1048576).toStringAsFixed(1)} MiB'),
                    _choices('sleep', t('Остановить заставку через', 'Stop screen saver after'), {
                      0: t('Никогда', 'Never'),
                      30: minutes[30]!,
                      60: t('1 час', '1 hour'),
                      120: t('2 часа', '2 hours'),
                      180: t('3 часа', '3 hours'),
                    }),
                    Text(
                      t(
                        'После остановки заставки отключение экрана зависит от настроек питания Android.',
                        'After the screen saver stops, Android power settings control when the display turns off.',
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () => _launch('powerSettings'),
                          child: Text(t('Экран и питание Android', 'Android display and power')),
                        ),
                        OutlinedButton(
                          onPressed: () => _launch('dreamSettings'),
                          child: Text(t('Системная заставка Android', 'Android screen saver')),
                        ),
                      ],
                    ),
                    if (_busy) const LinearProgressIndicator(),
                    if (_message case final message?) Text(message),
                  ],
                ),
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Закрыть', 'Close')))],
    );
  }

  Widget _clip(Map<Object?, Object?> clip, Set<String> themes) {
    final id = clip['id'] as String;
    final availableOffline = clip['bundled'] == true || clip['cached'] == true;
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          selected: themes.contains(id),
          label: Text(clip[widget.english ? 'en' : 'ru'] as String),
          onSelected: _busy
              ? null
              : (checked) {
                  if (checked) {
                    themes.add(id);
                  } else {
                    themes.remove(id);
                  }
                  _save('themes', themes.toList());
                },
        ),
        IconButton(
          tooltip: t('Предпросмотр', 'Preview'),
          onPressed: _busy ? null : () => _launch('show', id),
          icon: const Icon(Icons.play_arrow),
        ),
        IconButton(
          tooltip: clip['bundled'] == true
              ? t('Встроенное видео', 'Bundled video')
              : availableOffline
              ? t('Загружено', 'Downloaded')
              : t('Загрузить', 'Download'),
          onPressed: _busy || availableOffline ? null : () => _update('download', id),
          icon: Icon(availableOffline ? Icons.download_done : Icons.download),
        ),
        IconButton(
          tooltip: t('Автор и лицензия', 'Author and license'),
          onPressed: () => _credits(clip),
          icon: const Icon(Icons.info_outline),
        ),
      ],
    );
  }
}
