import 'package:flutter/material.dart';

import '../tv_text_field.dart';

/// The IPTV module can supply a catalog and playback route when enabled.
class TvChannel {
  const TvChannel(this.id, this.name, this.group);

  final String id;
  final String name;
  final String group;
}

class TvPage extends StatefulWidget {
  const TvPage({super.key, this.channels = const [], this.onPlay, this.english = false});

  final bool english;
  final List<TvChannel> channels;
  final ValueChanged<TvChannel>? onPlay;

  @override
  State<TvPage> createState() => _TvPageState();
}

class _TvPageState extends State<TvPage> {
  String _group = '';
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final available = widget.channels.isNotEmpty && widget.onPlay != null;
    final groups = {for (final channel in widget.channels) channel.group}.toList()..sort();
    final filtered = widget.channels
        .where((channel) => (_group.isEmpty || channel.group == _group) && channel.name.toLowerCase().contains(_query))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvTextField(
          enabled: available,
          onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: widget.english ? 'Search channels' : 'Поиск телеканалов',
            filled: true,
            fillColor: colors.surfaceContainerHighest,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 14),
        if (available)
          Wrap(
            spacing: 10,
            children: [
              for (final group in ['', ...groups])
                ChoiceChip(
                  label: Text(group.isEmpty ? (widget.english ? 'All channels' : 'Все каналы') : group),
                  selected: _group == group,
                  onSelected: (_) => setState(() => _group = group),
                ),
            ],
          ),
        Expanded(
          child: filtered.isEmpty || !available
              ? Center(
                  child: Text(
                    available
                        ? (widget.english ? 'No matching channels' : 'По запросу ничего не найдено')
                        : (widget.english
                              ? 'Connect IPTV to list channels'
                              : 'Телеканалы появятся после подключения IPTV'),
                    style: TextStyle(color: colors.onSurfaceVariant, fontSize: 16),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.only(top: 18),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 6,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1.55,
                  ),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) => FilledButton(
                    onPressed: () => widget.onPlay!(filtered[index]),
                    child: Text(filtered[index].name, textAlign: TextAlign.center),
                  ),
                ),
        ),
      ],
    );
  }
}
