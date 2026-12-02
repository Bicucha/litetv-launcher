import 'package:flauncher/lite_tv/tv_focus.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../tv_text_field.dart';
import 'package:flutter/services.dart';

import '../tv_button.dart';
import 'catalog.dart';
import 'guide_bar.dart';
import 'library.dart';
import 'parental_dialog.dart';

typedef TvStrings = String Function(String ru, String en);

class IptvPage extends StatefulWidget {
  const IptvPage({
    super.key,
    required this.library,
    required this.english,
    this.scrollController,
    this.contentActive = true,
  });

  final IptvLibrary library;
  final ScrollController? scrollController;
  final bool english, contentActive;

  @override
  State<IptvPage> createState() => _IptvPageState();
}

class _IptvPageState extends State<IptvPage> with WidgetsBindingObserver {
  String _query = '';
  bool get _favorites => widget.library.browseFavorites;
  set _favorites(bool value) => widget.library.browseFavorites = value;
  TvSource? get _source => widget.library.browseSource;
  Timer? _guideClock;
  Timer? _engageTimer;
  bool _engaged = false;

  String? _focusedKey;

  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleEngagement();
  }

  @override
  void didUpdateWidget(covariant IptvPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.contentActive && !oldWidget.contentActive && !_engaged) _scheduleEngagement();
  }

  void _scheduleEngagement() {
    _engageTimer?.cancel();
    if (!_foreground) return;
    if (widget.contentActive) {
      _engage();
    } else {
      _engageTimer = Timer(const Duration(milliseconds: 600), () {
        if (mounted && _foreground) setState(_engage);
      });
    }
  }

  void _engage() {
    _engaged = true;
    unawaited(widget.library.refreshBroadcast());
    unawaited(widget.library.refreshHistory());
    _startTimers();
  }

  bool get _foreground => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => true,
    _ => false,
  };

  void _startTimers() {
    _stopTimers();
    _guideClock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!_foreground || widget.library.channels.isEmpty) return;
      setState(() {});
    });
  }

  void _stopTimers() {
    _guideClock?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_engaged) {
        _startTimers();
      } else {
        _scheduleEngagement();
      }
    } else {
      _engageTimer?.cancel();
      _stopTimers();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _engageTimer?.cancel();
    _stopTimers();
    super.dispose();
  }

  void _sources() => showDialog<void>(
    context: context,
    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    builder: (_) => IptvSourcesDialog(library: widget.library, english: widget.english),
  );

  Future<void> _play(IptvChannel channel, List<IptvChannel> visible) async {
    try {
      await widget.library.play(channel, widget.english, lineup: visible);
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error.code == 'broadcast_unavailable'
                  ? t('Прошивка не открывает этот канал напрямую.', 'The firmware cannot open this channel directly.')
                  : t('Плеер не открылся.', 'Could not open playback.'),
            ),
          ),
        );
      }
    }
  }

  void _channelFocusChanged(String key, bool focused) {
    if (focused) {
      if (_focusedKey != key) setState(() => _focusedKey = key);
    } else if (_focusedKey == key) {
      setState(() => _focusedKey = null);
    }
  }

  String _sourceLabel(TvSource? source) => switch (source) {
    null => t('Все каналы', 'All channels'),
    TvSource.yaos => t('Яндекс ТВ', 'Yandex TV'),
    TvSource.antenna => t('Антенна', 'Antenna'),
    TvSource.iptv => 'IPTV',
  };

  void _channelOptions(String key, IptvChannel selected, List<IptvChannel> variants, bool favorite) {
    final library = widget.library;
    if (variants.length == 1) {
      unawaited(library.toggleFavorite(selected));
      return;
    }
    showDialog<void>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(selected.name),
        children: [
          for (final channel in variants)
            ListTile(
              autofocus: channel.id == selected.id,
              title: Text(_sourceLabel(library.sourceOf(channel))),
              subtitle: Text(channel.number.isNotEmpty ? channel.number : channel.name),
              selected: channel.id == selected.id,
              enabled: channel.available && !channel.locked,
              onTap: () {
                Navigator.pop(dialog);
                unawaited(library.preferSource(key, channel));
              },
            ),
          ListTile(
            title: Text(
              favorite ? t('Убрать из избранного', 'Remove from favorites') : t('В избранное', 'Add to favorites'),
            ),
            onTap: () {
              Navigator.pop(dialog);
              unawaited(library.toggleFavorite(selected, variants: variants));
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final library = widget.library;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final colors = Theme.of(context).colorScheme;
        final favorites = library.favoriteIds;
        final grouped = library.groupedChannels;
        final filtered = <({String key, IptvChannel channel, List<IptvChannel> variants})>[];
        for (final entry in grouped.entries) {
          final variants = entry.value;
          if (_favorites && !variants.any((channel) => favorites.contains(channel.id))) continue;
          final candidates = _source == null
              ? variants
              : variants.where((channel) => library.sourceOf(channel) == _source).toList();
          if (candidates.isEmpty || !candidates.any((channel) => matchesChannel(channel, _query))) continue;
          final preferred = library.preferredSource(entry.key);
          final selected =
              candidates
                  .where((channel) => channel.id == preferred && channel.available && !channel.locked)
                  .firstOrNull ??
              candidates.where((channel) => channel.available && !channel.locked).firstOrNull ??
              candidates.first;
          filtered.add((key: entry.key, channel: selected, variants: variants));
        }
        final lineup = filtered.map((row) => row.channel).toList();
        final now = DateTime.now();
        final list = library.showList;
        final focused = filtered.where((row) => row.key == _focusedKey).firstOrNull?.channel;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TvTextField(
                    enabled: library.channels.isNotEmpty,
                    onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: t('Поиск телеканалов', 'Search channels'),
                      filled: true,
                      fillColor: colors.surfaceContainerHighest,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide.none),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: library.channels.isEmpty ? null : () => library.setList(!list),
                  icon: Icon(list ? Icons.grid_view_outlined : Icons.view_list_outlined),
                  label: Text(list ? t('Сетка', 'Grid') : t('Список', 'List')),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _sources, child: Text(t('Источники IPTV', 'IPTV sources'))),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: TvFocusRegion(
                      child: FilterChip(
                        label: Text(t('Избранное', 'Favorites')),
                        selected: _favorites,
                        onSelected: (value) => setState(() {
                          _favorites = value;
                          library.browseSource = null;
                        }),
                      ),
                    ),
                  ),
                  for (final source in <TvSource?>[null, TvSource.yaos, TvSource.iptv, TvSource.antenna])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: TvFocusRegion(
                        child: ChoiceChip(
                          label: Text(_sourceLabel(source)),
                          selected: !_favorites && _source == source,
                          onSelected: (_) => setState(() {
                            library.browseSource = source;
                            _favorites = false;
                          }),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        !library.broadcastLoaded && _source != TvSource.iptv
                            ? t('Проверяем каналы прошивки…', 'Checking system TV channels…')
                            : _query.isEmpty && _source == TvSource.yaos
                            ? t(
                                'YaOS не предоставил каналы для каталога LiteTV.',
                                'YaOS did not provide channels to LiteTV.',
                              )
                            : _query.isEmpty && _source == TvSource.antenna
                            ? t(
                                'В системном каталоге нет каналов DVB-T/T2.',
                                'There are no DVB-T/T2 channels in the system catalog.',
                              )
                            : _query.isEmpty && !_favorites &&
                                  !library.channels.any((channel) => library.sourceOf(channel) == TvSource.iptv)
                            ? t('Добавьте M3U или M3U8 в источниках IPTV.', 'Add an M3U or M3U8 in IPTV sources.')
                            : t('Каналы не найдены.', 'No channels found.'),
                        style: TextStyle(color: colors.onSurfaceVariant, fontSize: 16),
                      ),
                    )
                  : GridView.builder(
                      controller: widget.scrollController,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: list ? 1 : 4,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        mainAxisExtent: list ? 68 : 144,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final row = filtered[i];
                        final channel = row.channel;
                        final favorite = row.variants.any((item) => favorites.contains(item.id));
                        final guide = library.guideFor(channel, now);
                        return ChannelTile(
                          key: ValueKey(row.key),
                          focusLabel: 'iptv-channel:${row.key}',
                          channel: channel,
                          list: list,
                          favorite: favorite,
                          source: _sourceLabel(library.sourceOf(channel)),
                          guide: guide,
                          showGuide: false,
                          loadBroadcast: channel.nativeSource == null || !_engaged ? null : library.broadcastDetails,
                          t: t,
                          onFocusChange: (focused) => _channelFocusChanged(row.key, focused),
                          onOpen: () async {
                            if (channel.locked) return;
                            await library.rememberSelection(row.key);
                            if (mounted) await _play(channel, lineup);
                          },
                          onFavorite: () => _channelOptions(row.key, channel, row.variants, favorite),
                        );
                      },
                    ),
            ),
            if (widget.contentActive && focused != null) ...[
              ChannelGuideBar(
                library: library,
                channel: focused,
                english: widget.english,
                subtitle: _sourceLabel(library.sourceOf(focused)),
              ),
              const SizedBox(height: 6),
            ],
            if (filtered.isNotEmpty)
              Text(
                t(
                  'OK — смотреть  ·  Долгое OK — избранное или источник',
                  'OK to play  ·  Hold OK for favorite or source',
                ),
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
          ],
        );
      },
    );
  }
}

class ChannelTile extends StatefulWidget {
  const ChannelTile({
    super.key,
    required this.channel,
    required this.favorite,
    required this.t,
    required this.onOpen,
    required this.onFavorite,
    this.list = false,
    this.source = '',
    this.loadBroadcast,
    this.focusLabel,
    this.showGuide = true,
    this.focusNode,
    this.onFocusChange,
    this.guide = (current: null, next: null),
  });
  final IptvChannel channel;
  final bool favorite, list, showGuide;
  final String? focusLabel;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final String source;
  final Future<BroadcastDetails?> Function(String)? loadBroadcast;
  final TvStrings t;
  final VoidCallback onOpen, onFavorite;
  final ({Programme? current, Programme? next}) guide;

  @override
  State<ChannelTile> createState() => _ChannelTileState();
}

class _ChannelTileState extends State<ChannelTile> {
  late final _node = widget.focusNode == null
      ? FocusNode(debugLabel: widget.focusLabel ?? 'iptv-${widget.channel.name}')
      : null;

  @override
  Widget build(BuildContext context) {
    final load = widget.loadBroadcast;
    if (load == null) return _tile(context, null);
    return FutureBuilder<BroadcastDetails?>(
      key: ValueKey(widget.channel.id),
      future: load(widget.channel.id),
      builder: (context, snapshot) => _tile(context, snapshot.data),
    );
  }

  @override
  void dispose() {
    _node?.dispose();
    super.dispose();
  }

  Widget _line(String text, {bool title = false}) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: title ? const TextStyle(fontWeight: FontWeight.bold) : null,
  );

  Widget _tile(BuildContext context, BroadcastDetails? broadcast) {
    final channel = widget.channel;
    final colors = Theme.of(context).colorScheme;
    final logo = channel.logo;
    final fallback = Icon(Icons.live_tv, color: colors.primary, size: 27);
    final icon = SizedBox(
      width: widget.list ? 48 : 75,
      height: widget.list ? 40 : 34,
      child: switch ((broadcast?.logo, logo)) {
        (final bytes?, _) => Image.memory(
          bytes,
          cacheWidth: 160,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        (_, final address?) => Image.network(
          address,
          cacheWidth: 160,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        _ => fallback,
      },
    );
    final guide = broadcast == null ? widget.guide : schedule(broadcast.programs, DateTime.now());
    final current = widget.showGuide ? guide.current : null;
    final next = widget.showGuide ? guide.next : null;
    final title = (widget.favorite ? '★ ' : '') + channel.name;
    final source = [
      if (channel.number.isNotEmpty) channel.number,
      if (widget.source.isNotEmpty) widget.source,
      if (channel.locked) widget.t('Заблокирован', 'Locked'),
      if (!channel.available) widget.t('Нет прямого запуска', 'Direct playback unavailable'),
    ].join(' · ');
    return TvButton(
      node: widget.focusNode ?? _node!,
      onFocusChange: widget.onFocusChange,
      onPressed: widget.onOpen,
      onLongPress: widget.onFavorite,
      builder: (_, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: focused ? colors.onSurface : Colors.transparent, width: 3),
        ),
        child: widget.list
            ? Row(
                children: [
                  icon,
                  const SizedBox(width: 9),
                  Expanded(
                    flex: 2,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [_line(title, title: true), if (source.isNotEmpty) _line(source)],
                    ),
                  ),
                  if (current != null)
                    Expanded(flex: 3, child: _line(widget.t('Сейчас', 'Now') + ' · ' + current.title)),
                  if (next != null) Expanded(flex: 3, child: _line(widget.t('Далее', 'Next') + ' · ' + next.title)),
                ],
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  icon,
                  _line(title, title: true),
                  if (source.isNotEmpty) _line(source),
                  if (current != null) _line(widget.t('Сейчас', 'Now') + ' · ' + current.title),
                  if (next != null) _line(widget.t('Далее', 'Next') + ' · ' + next.title),
                ],
              ),
      ),
    );
  }
}

class IptvSourcesDialog extends StatefulWidget {
  const IptvSourcesDialog({super.key, required this.library, required this.english});
  final IptvLibrary library;
  final bool english;

  @override
  State<IptvSourcesDialog> createState() => _IptvSourcesDialogState();
}

class _IptvSourcesDialogState extends State<IptvSourcesDialog> {
  final _address = TextEditingController();
  bool _guide = false;
  String? _message;
  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _load(String? source) async {
    if (_message != null) setState(() => _message = null);
    final mode = _guide;
    try {
      final imported = await widget.library.importSource(guide: mode, address: source);
      if (!mounted) return;
      if (imported) {
        setState(
          () => _message = mode
              ? t('Программа обновлена.', 'Guide updated.')
              : t('Всего каналов', 'Total channels') + ': ' + widget.library.channels.length.toString(),
        );
      }
    } on Exception {
      if (!mounted) return;
      setState(
        () => _message = mode
            ? t(
                'Не удалось прочитать XMLTV. Сначала добавьте список каналов и проверьте источник программы.',
                'Could not read XMLTV. Import a playlist first and check the guide source.',
              )
            : t(
                'Не удалось прочитать список. Проверьте формат, адрес и соединение.',
                'Could not read the playlist. Check the format, address, and connection.',
              ),
      );
    }
  }

  Future<void> _remove(IptvSource source) async {
    final accepted = await showDialog<bool>(
      context: context,
      animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
      builder: (_) => AlertDialog(
        title: Text(t('Удалить плейлист?', 'Remove playlist?')),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(t('Отмена', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(t('Удалить', 'Remove'))),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    try {
      await widget.library.removeSource(source);
    } on Exception {
      if (mounted) setState(() => _message = t('Не удалось удалить плейлист.', 'Could not remove playlist.'));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.library,
    builder: (context, _) {
      final busy = widget.library.loading;
      final canEdit = widget.library.parental.canManage;
      final saved = _guide ? widget.library.guideAddress : null;
      return AlertDialog(
        title: Text(t('Источники IPTV', 'IPTV sources')),
        content: SizedBox(
          width: 550,
          child: !canEdit
              ? FilledButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    animationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
                    builder: (_) => ParentalDialog(library: widget.library, english: widget.english),
                  ),
                  child: Text(t('Разблокировать источники по PIN', 'Unlock sources with PIN')),
                )
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          TvFocusRegion(
                            child: ChoiceChip(
                              autofocus: true,
                              label: const Text('M3U / M3U8'),
                              selected: !_guide,
                              onSelected: busy
                                  ? null
                                  : (_) => setState(() {
                                      _guide = false;
                                      _message = null;
                                    }),
                            ),
                          ),
                          TvFocusRegion(
                            child: ChoiceChip(
                              label: const Text('XMLTV / .gz'),
                              selected: _guide,
                              onSelected: busy
                                  ? null
                                  : (_) => setState(() {
                                      _guide = true;
                                      _message = null;
                                    }),
                            ),
                          ),
                        ],
                      ),
                      TvTextField(
                        controller: _address,
                        enabled: !busy,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(labelText: t('Адрес HTTP(S)', 'HTTP(S) address')),
                        onSubmitted: busy ? null : _load,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          FilledButton(
                            onPressed: busy ? null : () => _load(_address.text),
                            child: Text(t('Загрузить по адресу', 'Load from URL')),
                          ),
                          OutlinedButton(
                            onPressed: busy ? null : () => _load(null),
                            child: Text(t('Открыть файл', 'Open file')),
                          ),
                          if (saved != null)
                            OutlinedButton(
                              onPressed: busy ? null : () => _load(saved),
                              child: Text(t('Обновить', 'Refresh')),
                            ),
                        ],
                      ),
                      if (!_guide)
                        for (final (index, source) in widget.library.sources.indexed)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              source.label.isEmpty
                                  ? t('Локальный плейлист', 'Local playlist') + ' ' + (index + 1).toString()
                                  : source.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(t('Каналов', 'Channels') + ' · ' + source.channels.length.toString()),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (source.address case final address?)
                                  IconButton(
                                    tooltip: t('Обновить плейлист', 'Refresh playlist'),
                                    onPressed: busy ? null : () => _load(address),
                                    icon: const Icon(Icons.refresh),
                                  ),
                                IconButton(
                                  tooltip: t('Удалить плейлист', 'Remove playlist'),
                                  onPressed: busy ? null : () => _remove(source),
                                  icon: const Icon(Icons.delete_outline),
                                ),
                              ],
                            ),
                          ),
                      if (busy)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(t('Чтение источника…', 'Reading source…')),
                        ),
                      if (_message case final message?)
                        Padding(padding: const EdgeInsets.only(top: 8), child: Text(message)),
                    ],
                  ),
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Закрыть', 'Close')))],
      );
    },
  );
}
