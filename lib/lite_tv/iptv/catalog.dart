import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

enum TvSource { iptv, yaos, antenna }

class IptvChannel {
  const IptvChannel({
    required this.id,
    required this.name,
    required this.url,
    this.group = '',
    this.guideId = '',
    this.logo,
    this.hls = false,
    this.alias = '',
    this.nativeSource,
    this.number = '',
    this.locked = false,
    this.available = true,
  });

  final String id, name, url, group, guideId;
  final String? logo;
  final bool hls;
  final String alias;
  final TvSource? nativeSource;
  final String number;
  final bool locked, available;

  factory IptvChannel.fromBroadcast(Map raw) => IptvChannel(
    id: raw['id'] as String,
    name: raw['name'] as String,
    url: '',
    nativeSource: raw['kind'] == 'yaos' ? TvSource.yaos : TvSource.antenna,
    number: raw['number'] as String,
    locked: raw['blocked'] == true,
    available: raw['available'] == true,
  );

  factory IptvChannel.fromJson(Map json) => IptvChannel(
    id: json['id'] as String,
    name: json['name'] as String,
    url: json['url'] as String,
    group: json['group'] as String,
    guideId: json['guide'] as String,
    logo: json['logo'] as String?,
    hls: json['hls'] == true,
    alias: json['alias'] as String? ?? '',
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'group': group,
    'guide': guideId,
    'logo': logo,
    'hls': hls,
    'alias': alias,
  };
}

class Programme {
  const Programme(this.starts, this.ends, this.title);
  final DateTime starts, ends;
  final String title;

  factory Programme.fromJson(List json) => Programme(
    DateTime.fromMillisecondsSinceEpoch(json[0] as int, isUtc: true),
    DateTime.fromMillisecondsSinceEpoch(json[1] as int, isUtc: true),
    json[2] as String,
  );

  List<Object> toJson() => [starts.millisecondsSinceEpoch, ends.millisecondsSinceEpoch, title];
}

String _id(String url) => sha256.convert(utf8.encode(url)).toString();

Uri? mediaUri(String value, [Uri? base]) {
  final raw = Uri.tryParse(value.trim());
  if (raw == null || value.trim().isEmpty) return null;
  final resolved = base?.resolveUri(raw) ?? raw;
  return (resolved.scheme == 'https' || resolved.scheme == 'http') &&
          resolved.host.isNotEmpty &&
          resolved.userInfo.isEmpty
      ? resolved
      : null;
}

final _attribute = RegExp(r'([\w-]+)="([^"]*)"');
final _titleDivider = RegExp(r',(?=(?:[^"]*"[^"]*")*[^"]*$)');

List<IptvChannel> parsePlaylist(String source, {Uri? base, String? singleName}) {
  final lines = const LineSplitter().convert(source.trimLeft().replaceFirst('\ufeff', ''));
  if (lines.any((line) => line.startsWith('#EXT-X-'))) {
    if (base == null) throw const FormatException('An HLS manifest needs a direct HTTP(S) address');
    final name = singleName ?? 'HLS';
    return [IptvChannel(id: _id(base.toString()), name: name, url: base.toString(), hls: true)];
  }
  final result = <IptvChannel>[];
  final seen = <String>{};
  String? entry;
  String? group;
  for (final line in lines) {
    final text = line.trim();
    if (text.startsWith('#EXTINF:')) {
      entry = text;
      group = null;
      continue;
    }
    if (text.startsWith('#EXTGRP:')) {
      group = text.substring('#EXTGRP:'.length).trim();
      continue;
    }
    if (text.startsWith('#') || text.isEmpty) continue;
    final url = mediaUri(text, base)?.toString();
    final metadata = entry;
    entry = null;
    if (url == null || !seen.add(url)) continue;
    final divider = metadata == null ? null : _titleDivider.firstMatch(metadata);
    final title = divider == null ? null : metadata!.substring(divider.end).trim();
    final tags = <String, String>{
      if (metadata != null)
        for (final match in _attribute.allMatches(divider == null ? metadata : metadata.substring(0, divider.start)))
          match[1]!: match[2]!,
    };
    final guideId = tags['tvg-id']?.trim() ?? '';
    result.add(
      IptvChannel(
        id: _id(url),
        name: (title?.isNotEmpty ?? false) ? title! : tags['tvg-name'] ?? Uri.parse(url).host,
        url: url,
        guideId: guideId,
        alias: tags['tvg-name']?.trim() ?? '',
        group: tags['group-title'] ?? group ?? '',
        logo: mediaUri(tags['tvg-logo'] ?? '', base)?.toString(),
      ),
    );
    group = null;
    if (result.length == 10000) break;
  }
  if (result.isEmpty) throw const FormatException('No usable HTTP(S) streams');
  return result;
}

final _xmlTime = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?(?:\s+([+-])(\d{2})(\d{2})|\s+UTC)?$');

DateTime? _date(String value) {
  final m = _xmlTime.firstMatch(value.trim());
  if (m == null) return null;
  int n(int group) => int.parse(m[group] ?? '0');
  final raw = DateTime.utc(n(1), n(2), n(3), n(4), n(5), n(6));
  if (raw.year != n(1) ||
      raw.month != n(2) ||
      raw.day != n(3) ||
      raw.hour != n(4) ||
      raw.minute != n(5) ||
      raw.second != n(6) ||
      n(8) > 23 ||
      n(9) > 59) {
    return null;
  }
  final offset = Duration(hours: n(8), minutes: n(9));
  return m[7] == '-' ? raw.add(offset) : raw.subtract(offset);
}

Map<String, List<Programme>> parseGuide(String source, Set<String> wanted, DateTime now) {
  final doc = XmlDocument.parse(source);
  if (doc.rootElement.name.local != 'tv') throw const FormatException('Expected an XMLTV document');
  final result = <String, List<Programme>>{};
  final after = now.add(const Duration(days: 3));
  final before = now.subtract(const Duration(hours: 6));
  var count = 0;
  for (final entry in doc.rootElement.findElements('programme')) {
    final id = entry.getAttribute('channel');
    if (id == null || !wanted.contains(id)) continue;
    final start = _date(entry.getAttribute('start') ?? '');
    final stop = _date(entry.getAttribute('stop') ?? '');
    final title = entry.getElement('title')?.innerText.trim();
    if (start == null ||
        stop == null ||
        title == null ||
        title.isEmpty ||
        !stop.isAfter(start) ||
        !stop.isAfter(before) ||
        start.isAfter(after)) {
      continue;
    }
    (result[id] ??= []).add(Programme(start, stop, title));
    if (++count >= 50000) break;
  }
  for (final list in result.values) {
    list.sort((a, b) => a.starts.compareTo(b.starts));
  }
  return result;
}

({Programme? current, Programme? next}) schedule(List<Programme> guide, DateTime now) {
  Programme? current;
  Programme? next;
  for (final show in guide) {
    if (show.starts.isAfter(now)) {
      next = show;
      break;
    }
    if (show.ends.isAfter(now)) current = show;
  }
  return (current: current, next: next);
}

class IptvSource {
  const IptvSource(this.id, this.address, this.label, this.channels);
  final String id, label;
  final String? address;
  final List<IptvChannel> channels;

  factory IptvSource.fromJson(Map raw) => IptvSource(
    raw['id'] as String,
    raw['address'] as String?,
    raw['label'] as String,
    (raw['channels'] as List).cast<Map>().map(IptvChannel.fromJson).toList(),
  );

  Map<String, Object?> toJson() => {'id': id, 'address': address, 'label': label, 'channels': channels};

  factory IptvSource.imported(Uri? uri, List<IptvChannel> channels, List<int> raw) {
    if (uri == null) return IptvSource(sha256.convert(raw).toString(), null, '', channels);
    final path = uri.pathSegments.where((part) => part.isNotEmpty).lastOrNull;
    return IptvSource(_id(uri.toString()), uri.toString(), path == null ? uri.host : uri.host + ' / ' + path, channels);
  }
}

List<IptvSource> readSources(Map raw) {
  final sources = raw['sources'];
  if (sources is List) return sources.cast<Map>().map(IptvSource.fromJson).toList();
  final channels = (raw['channels'] as List).cast<Map>().map(IptvChannel.fromJson).toList();
  if (channels.isEmpty) return [];
  return [IptvSource.imported(mediaUri(raw['playlist'] as String? ?? ''), channels, utf8.encode('legacy'))];
}

List<IptvChannel> combineSources(Iterable<IptvSource> sources) {
  final combined = <String, IptvChannel>{};
  for (final source in sources) {
    for (final channel in source.channels) {
      combined.putIfAbsent(channel.id, () => channel);
      if (combined.length == 10000) return combined.values.toList();
    }
  }
  return combined.values.toList();
}

const _russian = {
  'а': 'a',
  'б': 'b',
  'в': 'v',
  'г': 'g',
  'д': 'd',
  'е': 'e',
  'ё': 'e',
  'ж': 'zh',
  'з': 'z',
  'и': 'i',
  'й': 'y',
  'к': 'k',
  'л': 'l',
  'м': 'm',
  'н': 'n',
  'о': 'o',
  'п': 'p',
  'р': 'r',
  'с': 's',
  'т': 't',
  'у': 'u',
  'ф': 'f',
  'х': 'kh',
  'ц': 'ts',
  'ч': 'ch',
  'ш': 'sh',
  'щ': 'shch',
  'ъ': '',
  'ы': 'y',
  'ь': '',
  'э': 'e',
  'ю': 'yu',
  'я': 'ya',
};

String _latin(String text) => text.split('').map((char) => _russian[char] ?? char).join();

bool matchesChannel(IptvChannel channel, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  final fields = [channel.name, channel.alias, channel.group];
  return fields.any((value) {
    final field = value.toLowerCase();
    return field.contains(needle) || _latin(field).contains(_latin(needle));
  });
}

// Only combine equal names across sources. Different explicit EPG identities
// identify distinct services even when the display names happen to match.
Map<String, List<IptvChannel>> groupTvChannels(Iterable<IptvChannel> channels) {
  final grouped = <String, List<IptvChannel>>{};
  for (final channel in channels) {
    final name = channel.name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    (grouped[name] ??= []).add(channel);
  }
  final result = <String, List<IptvChannel>>{};
  for (final entry in grouped.entries) {
    final identities = entry.value.map((channel) => channel.guideId).where((id) => id.isNotEmpty).toSet();
    if (identities.length > 1) {
      for (final channel in entry.value) {
        final key = channel.guideId.isEmpty ? channel.id : channel.guideId;
        (result['${entry.key}:$key'] ??= []).add(channel);
      }
    } else {
      result[entry.key] = entry.value;
    }
  }
  return result;
}
