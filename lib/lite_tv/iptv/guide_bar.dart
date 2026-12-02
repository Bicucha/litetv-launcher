import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../widgets/marquee_text.dart';
import 'catalog.dart';
import 'library.dart';

/// Компактный блок «Сейчас» и «Далее» для одного канала.
///
/// Локальные плейлисты читают расписание из уже загруженного XMLTV при каждой
/// отрисовке. Для каналов прошивки используется кешированный ответ
/// [IptvLibrary.broadcastDetails], а ответ прошлого канала отбрасывается по
/// номеру запроса, поэтому быстрая смена фокуса не подменяет расписание.
class ChannelGuideBar extends StatefulWidget {
  const ChannelGuideBar({
    super.key,
    required this.library,
    required this.channel,
    required this.english,
    this.subtitle,
  });

  final IptvLibrary library;
  final IptvChannel channel;
  final bool english;
  final String? subtitle;

  @override
  State<ChannelGuideBar> createState() => _ChannelGuideBarState();
}

class _ChannelGuideBarState extends State<ChannelGuideBar> {
  BroadcastDetails? _details;
  bool _ready = false;
  int _token = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ChannelGuideBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channel.id != widget.channel.id) _load();
  }

  @override
  void dispose() {
    _token++;
    super.dispose();
  }

  void _load() {
    final channel = widget.channel;
    final token = ++_token;
    _details = null;
    _ready = channel.nativeSource == null;
    if (channel.nativeSource == null) return;
    unawaited(
      widget.library.broadcastDetails(channel.id).then((details) {
        if (!mounted || token != _token) return;
        setState(() {
          _details = details;
          _ready = true;
        });
      }),
    );
  }

  String _t(String ru, String en) => widget.english ? en : ru;

  String _window(Programme programme) {
    final format = DateFormat.Hm();
    return '${format.format(programme.starts.toLocal())}–${format.format(programme.ends.toLocal())}';
  }

  Widget _slot(String label, Programme? programme, bool ready, ColorScheme colors) {
    final title = programme?.title.trim();
    final empty = _t('Нет данных', 'No data');
    final text = programme == null ? (ready ? empty : '…') : (title == null || title.isEmpty ? empty : title);
    return Expanded(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
          const SizedBox(height: 2),
          Row(
            children: [
              Flexible(
                child: MarqueeText(
                  text,
                  respectReduceMotion: false,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                ),
              ),
              if (programme != null) ...[
                const SizedBox(width: 8),
                Text(
                  _window(programme),
                  maxLines: 1,
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final channel = widget.channel;
    final now = DateTime.now();
    final guide = channel.nativeSource == null
        ? widget.library.guideFor(channel, now)
        : (_details == null ? (current: null, next: null) : schedule(_details!.programs, now));
    final ready = channel.nativeSource == null || _ready;
    final subtitle = widget.subtitle;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                if (subtitle != null && subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _slot(_t('Сейчас', 'Now'), guide.current, ready, colors),
          const SizedBox(width: 12),
          _slot(_t('Далее', 'Next'), guide.next, ready, colors),
        ],
      ),
    );
  }
}
