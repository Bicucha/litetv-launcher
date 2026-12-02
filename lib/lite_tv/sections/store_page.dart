import 'package:flauncher/lite_tv/tv_focus.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../tv_text_field.dart';
import 'package:flutter/services.dart';

enum StoreProvider {
  play('com.android.vending', 'Google Play'),
  aurora('com.aurora.store', 'Aurora Store');

  const StoreProvider(this.package, this.title);
  final String package, title;
}

enum StoreCategory { video, tools, audio }

class CatalogApp {
  const CatalogApp(this.package, this.name, this.category, this.tv, this.ru, this.en, this.icon);
  final String package, name, ru, en;
  final StoreCategory category;
  final bool? tv;
  final IconData icon;
}

const storeCatalog = [
  CatalogApp(
    'org.videolan.vlc',
    'VLC',
    StoreCategory.video,
    true,
    'Локальное видео и сетевые потоки.',
    'Local media and network streams.',
    Icons.play_circle_outline,
  ),
  CatalogApp(
    'org.xbmc.kodi',
    'Kodi',
    StoreCategory.video,
    true,
    'Медиатека для локальных файлов и сетевых папок.',
    'Media center for local files and network folders.',
    Icons.ondemand_video,
  ),
  CatalogApp(
    'com.google.android.youtube.tv',
    'YouTube',
    StoreCategory.video,
    true,
    'Приложение YouTube для телевизоров.',
    'YouTube for televisions.',
    Icons.smart_display_outlined,
  ),
  CatalogApp(
    'com.plexapp.android',
    'Plex',
    StoreCategory.video,
    true,
    'Доступ к медиатеке Plex и её источникам.',
    'Access to Plex libraries and sources.',
    Icons.tv,
  ),
  CatalogApp(
    'org.jellyfin.androidtv',
    'Jellyfin',
    StoreCategory.video,
    true,
    'TV-клиент для собственного сервера Jellyfin.',
    'TV client for your own Jellyfin server.',
    Icons.video_library_outlined,
  ),
  CatalogApp(
    'com.yablio.sendfilestotv',
    'Send Files to TV',
    StoreCategory.tools,
    true,
    'Передача файлов на телевизор в локальной сети.',
    'Send files to a TV over the local network.',
    Icons.file_upload_outlined,
  ),
  CatalogApp(
    'com.spotify.tv.android',
    'Spotify',
    StoreCategory.audio,
    true,
    'Музыка и подкасты на телевизоре.',
    'Music and podcasts on TV.',
    Icons.music_note_outlined,
  ),
  CatalogApp(
    'com.android.chrome',
    'Chrome',
    StoreCategory.tools,
    false,
    'Браузер для мобильного Android.',
    'Web browser for mobile Android.',
    Icons.language,
  ),
];

class StoreRouter {
  const StoreRouter();

  static const _system = MethodChannel('com.litetv.launcher/system');

  Future<List<StoreProvider>> available() async {
    final packages = await _system.invokeListMethod<String>('storesAvailable') ?? const [];
    return StoreProvider.values.where((provider) => packages.contains(provider.package)).toList();
  }

  static List<StoreProvider> order(List<StoreProvider> available, String preferred) => [
    ...available.where((store) => store.name == preferred),
    ...available.where((store) => store.name != preferred),
  ];

  Future<StoreProvider?> open(List<StoreProvider> stores, {String? app, String? query}) async {
    for (final provider in stores) {
      try {
        if (await _system.invokeMethod<bool>('openStore', {
              'store': provider.package,
              if (app != null) 'app': app,
              if (query != null) 'query': query,
            }) ==
            true) {
          return provider;
        }
      } on PlatformException {
        // The next provider can still offer the requested listing.
      }
    }
    return null;
  }
}

class StorePage extends StatefulWidget {
  const StorePage({
    super.key,
    required this.english,
    required this.isInstalled,
    required this.preferred,
    required this.launch,
    this.router = const StoreRouter(),
    this.scrollController,
  });

  final bool english;
  final bool Function(String packageName) isInstalled;
  final String preferred;
  final Future<void> Function(String packageName) launch;
  final StoreRouter router;
  final ScrollController? scrollController;

  @override
  State<StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<StorePage> with WidgetsBindingObserver {
  String _query = '';
  StoreCategory? _category;
  List<StoreProvider> _available = const [];
  bool _opening = false;

  String t(String ru, String en) => widget.english ? en : ru;

  Future<void> _update() async {
    List<StoreProvider> available;
    try {
      available = await widget.router.available();
    } on MissingPluginException {
      available = StoreProvider.values.where((store) => widget.isInstalled(store.package)).toList();
    } on PlatformException {
      available = const [];
    }
    if (mounted) setState(() => _available = available);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_update());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_update());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _label(StoreCategory category) => switch (category) {
    StoreCategory.video => t('Видео', 'Video'),
    StoreCategory.tools => t('Инструменты', 'Tools'),
    StoreCategory.audio => t('Музыка', 'Music'),
  };

  Future<void> _open({String? app, String? query}) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final stores = StoreRouter.order(await widget.router.available(), widget.preferred);
      if (await widget.router.open(stores, app: app, query: query) != null) return;
      if (query != null && stores.isNotEmpty) {
        await widget.launch(stores.first.package);
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('Подходящий магазин сейчас недоступен.', 'No compatible store is available.'))),
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(t('Android не открыл магазин.', 'Android could not open the store.'))));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _card(CatalogApp app) => showDialog<void>(
    context: context,
    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    builder: (context) {
      final onDevice = widget.isInstalled(app.package);
      final support = switch (app.tv) {
        true => t(
          'Есть интерфейс Android TV. Доступность для устройства проверит магазин.',
          'Has an Android TV interface. The store checks device availability.',
        ),
        false => t(
          'Мобильный интерфейс. Поддержка пульта ограничена.',
          'Mobile interface with limited remote support.',
        ),
        null => t('Поддержка Android TV не подтверждена.', 'Android TV support is unconfirmed.'),
      };
      return AlertDialog(
        title: Text(app.name),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.english ? app.en : app.ru),
              const SizedBox(height: 12),
              Text(support),
              const SizedBox(height: 8),
              Text(onDevice ? t('Установлено', 'Installed') : app.package),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Закрыть', 'Close'))),
          if (_available.isNotEmpty)
            FilledButton(
              autofocus: !onDevice,
              onPressed: () {
                Navigator.pop(context);
                _open(app: app.package);
              },
              child: Text(t('Открыть в магазине', 'View in store')),
            ),
          if (onDevice)
            FilledButton(
              autofocus: true,
              onPressed: () {
                Navigator.pop(context);
                widget.launch(app.package);
              },
              child: Text(t('Запустить', 'Launch')),
            ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final matches = storeCatalog
        .where(
          (app) =>
              (_category == null || _category == app.category) &&
              (app.name.toLowerCase().contains(_query) ||
                  app.package.toLowerCase().contains(_query) ||
                  (widget.english ? app.en : app.ru).toLowerCase().contains(_query)),
        )
        .toList();
    final selected = StoreRouter.order(_available, widget.preferred).firstOrNull;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TvTextField(
                decoration: InputDecoration(
                  hintText: t('Поиск приложений', 'Find applications'),
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  fillColor: colors.surfaceContainerHighest,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide.none),
                ),
                onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
                onSubmitted: (value) {
                  if (value.trim().isNotEmpty && _available.isNotEmpty) _open(query: value.trim());
                },
              ),
            ),
            if (_available.isNotEmpty) ...[
              const SizedBox(width: 12),
              FilledButton(
                onPressed: _opening
                    ? null
                    : () => _query.isEmpty ? widget.launch(selected!.package) : _open(query: _query),
                child: Text(_query.isEmpty ? selected!.title : t('Искать в магазине', 'Search the store')),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final category in <StoreCategory?>[null, ...StoreCategory.values])
              TvFocusRegion(
                child: ChoiceChip(
                  label: Text(category == null ? t('Все', 'All') : _label(category)),
                  selected: category == _category,
                  onSelected: (_) => setState(() => _category = category),
                ),
              ),
          ],
        ),
        if (_available.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(t('Подключите магазин для установки приложений.', 'Connect a store to install apps.')),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: matches.isEmpty
              ? Center(child: Text(t('Приложения не найдены.', 'No applications found.')))
              : GridView.builder(
                  controller: widget.scrollController,
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    mainAxisExtent: 124,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemCount: matches.length,
                  itemBuilder: (context, index) {
                    final app = matches[index];
                    return OutlinedButton(
                      style: tvFocusStyle(colors).copyWith(
                        side: WidgetStateProperty.resolveWith(
                          (states) => BorderSide(
                            color: states.contains(WidgetState.focused) ? colors.onSurface : colors.outlineVariant,
                            width: states.contains(WidgetState.focused) ? 3 : 1,
                          ),
                        ),
                        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                        backgroundColor: WidgetStateProperty.resolveWith(
                          (states) => hasTvFocus(states) ? colors.primaryContainer : colors.surfaceContainerHighest,
                        ),
                      ),
                      onPressed: () => _card(app),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(app.icon, size: 28),
                          const SizedBox(height: 6),
                          Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text(
                            widget.isInstalled(app.package)
                                ? t('Установлено', 'Installed')
                                : app.tv == true
                                ? 'Android TV'
                                : _label(app.category),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
