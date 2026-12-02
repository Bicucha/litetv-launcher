import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog.dart';
import 'parental.dart';

typedef BroadcastDetails = ({Uint8List? logo, List<Programme> programs});

class IptvLibrary extends ChangeNotifier {
  IptvLibrary(this._prefs) : parental = ParentalPolicy(_prefs);

  static const _platform = MethodChannel('com.litetv.launcher/iptv');
  static const _limit = 16 * 1024 * 1024;
  final SharedPreferences _prefs;
  late List<IptvChannel> _channels = _combinedChannels();

  List<IptvChannel> _broadcast = const [];
  final _broadcastDetails = <String, ({DateTime expires, Future<BroadcastDetails?> data})>{};

  Future<BroadcastDetails?> broadcastDetails(String id, {bool includeGuide = true}) {
    final now = DateTime.now();
    final key = includeGuide ? id : 'logo:$id';
    final full = _broadcastDetails[id];
    if (full != null && full.expires.isAfter(now)) return full.data;
    final cached = _broadcastDetails[key];
    if (cached != null && cached.expires.isAfter(now)) return cached.data;
    if (_broadcastDetails.length >= 48 && !_broadcastDetails.containsKey(key)) {
      _broadcastDetails.remove(_broadcastDetails.keys.first);
    }
    final data = _readBroadcastDetails(id, includeGuide);
    _broadcastDetails[key] = (expires: now.add(const Duration(minutes: 5)), data: data);
    return data;
  }

  Future<BroadcastDetails?> _readBroadcastDetails(String id, bool includeGuide) async {
    if (_broadcastChecked == null) await refreshBroadcast();
    if (_disposed) return null;
    try {
      final row = await _platform.invokeMapMethod<String, Object?>(
        includeGuide ? 'broadcastDetails' : 'broadcastLogo',
        id,
      );
      if (row == null) return null;
      final programs = (row['programs'] as List).cast<List>().map(Programme.fromJson).toList(growable: false);
      return (logo: row['logo'] as Uint8List?, programs: programs);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void>? _broadcastRefresh;
  bool broadcastLoaded = false;
  TvSource sourceOf(IptvChannel channel) => channel.nativeSource ?? TvSource.iptv;

  DateTime? _broadcastChecked;

  Future<void> refreshBroadcast() {
    final checked = _broadcastChecked;
    if (checked != null && DateTime.now().difference(checked) < const Duration(minutes: 10)) {
      return Future.value();
    }
    return _broadcastRefresh ??= _readBroadcast().whenComplete(() {
      _broadcastRefresh = null;
    });
  }

  Future<void> _readBroadcast() async {
    await prepare();
    if (_disposed) return;
    try {
      final result = await _platform.invokeListMethod<Map>('broadcastChannels') ?? const [];
      if (_disposed) return;
      _broadcastChecked = DateTime.now();
      final snapshot = jsonEncode(result);
      if (snapshot != (_prefs.getString('tvBroadcastSnapshot') ?? '[]')) {
        _broadcast = result.map(IptvChannel.fromBroadcast).toList(growable: false);
        _rebuildChannels();
        if (result.isNotEmpty) {
          await _prefs.setString('tvBroadcastSnapshot', snapshot);
        } else {
          await _prefs.remove('tvBroadcastSnapshot');
        }
      }
    } on MissingPluginException {
      // The desktop build has no Android TV provider.
    } on PlatformException {
      // Retain the last snapshot if the TV provider is temporarily unavailable.
    } finally {
      broadcastLoaded = true;
      _changed();
    }
  }

  List<IptvChannel> _combinedChannels() => [...combineSources(_sources), ..._broadcast];

  void _rebuildChannels() {
    _channels = _combinedChannels();
    _allowed = null;
    _grouped = null;
  }

  final ParentalPolicy parental;
  List<IptvChannel>? _allowed;
  List<IptvChannel> get channels => parental.canManage
      ? _channels
      : (_allowed ??= _channels.where((channel) => !parental.blocks(channel.group)).toList(growable: false));
  Map<String, List<IptvChannel>>? _grouped;
  Map<String, List<IptvChannel>> get groupedChannels => _grouped ??= groupTvChannels(channels);

  List<IptvChannel> get recentChannels {
    final groups = groupedChannels;
    final byId = {
      for (final group in groups.entries)
        for (final channel in group.value) channel.id: group.key,
    };
    final seen = <String>{};
    return [
      for (final id in recentIds)
        if (byId[id] case final key?)
          if (seen.add(key))
            groups[key]!.firstWhere(
              (channel) => channel.id == preferredSource(key) && channel.available && !channel.locked,
              orElse: () => groups[key]!.firstWhere((channel) => channel.id == id),
            ),
    ];
  }

  Set<String> get groups => {for (final channel in _channels) channel.group};
  void policyChanged() {
    _allowed = null;
    _grouped = null;
    _changed();
  }

  Map<String, List<Programme>> _guide = const {};
  List<IptvSource> _sources = const [];
  List<IptvSource> get sources => List.unmodifiable(_sources);
  List<String> recentIds = const [];
  String? guideAddress;
  String? lastId;
  bool loading = false;
  bool _disposed = false;
  Future<void>? _load;

  bool get showList => _prefs.getBool('iptvList') ?? false;
  Set<String> get favoriteIds => (_prefs.getStringList('iptvFavorites') ?? const <String>[]).toSet();
  IptvChannel? get last => channels.where((channel) => channel.id == lastId).firstOrNull;
  List<IptvChannel> get favorites {
    final ids = favoriteIds;
    return channels.where((channel) => ids.contains(channel.id)).take(12).toList();
  }

  Future<void> prepare() => _load ??= _restore();

  Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File(directory.path + '/iptv-catalog.json');
  }

  Future<void> _restore() async {
    try {
      final file = (_prefs.getBool('iptvConfigured') ?? false) ? await _file() : null;
      if (file != null && await file.exists()) {
        final data = await Isolate.run(() {
          final raw = jsonDecode(file.readAsStringSync()) as Map;
          final guide = (raw['guide'] as Map).cast<String, List>();
          return (
            sources: readSources(raw),
            guide: guide.map((id, entries) => MapEntry(id, entries.cast<List>().map(Programme.fromJson).toList())),

            guideUrl: raw['guideUrl'] as String?,
          );
        });
        _sources = data.sources;
        _rebuildChannels();
        _guide = data.guide;

        guideAddress = data.guideUrl;
      }
    } on FileSystemException {
      // A missing catalog is recoverable by importing it again.
    } on FormatException {
      // An invalid catalog can be replaced.
    } on TypeError {
      // Allow new imports after an incompatible on-disk format.
    }
    final snapshot = _prefs.getString('tvBroadcastSnapshot');
    if (snapshot != null) {
      try {
        final rows = (jsonDecode(snapshot) as List).cast<Map>();
        _broadcast = rows.map(IptvChannel.fromBroadcast).toList(growable: false);
        _rebuildChannels();
      } on FormatException {
        // Ignore an unreadable cached snapshot.
      } on TypeError {
        // Ignore a snapshot from an incompatible version.
      }
    }
    try {
      await _loadHistory();
    } on PlatformException {
      lastId = null;
    } on MissingPluginException {
      lastId = null;
    }
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _write(List<IptvSource> sources, Map<String, List<Programme>> guide, String? guideUrl) async {
    final target = await _file();
    await target.parent.create(recursive: true);
    await Isolate.run(() {
      final pending = File(target.path + '.tmp');
      pending.writeAsStringSync(jsonEncode({'sources': sources, 'guide': guide, 'guideUrl': guideUrl}), flush: true);
      pending.renameSync(target.path);
    });
    await _prefs.setBool('iptvConfigured', true);
    _sources = sources;
    _rebuildChannels();
    _allowed = null;
    _guide = guide;
    guideAddress = guideUrl;
    _changed();
  }

  Future<void> toggleFavorite(IptvChannel channel, {Iterable<IptvChannel> variants = const []}) async {
    final updated = favoriteIds;
    final ids = {channel.id, ...variants.map((item) => item.id)};
    if (ids.any(updated.contains)) {
      updated.removeAll(ids);
    } else {
      updated.add(channel.id);
    }
    await _prefs.setStringList('iptvFavorites', updated.toList());
    _changed();
  }

  Future<void> setList(bool list) async {
    await _prefs.setBool('iptvList', list);
    _changed();
  }

  ({Programme? current, Programme? next}) guideFor(IptvChannel channel, DateTime now) =>
      schedule(_guide[channel.guideId] ?? const [], now);

  Future<bool> importSource({required bool guide, String? address}) async {
    if (!parental.canManage) throw const FormatException('Sources require the parental PIN');
    if (loading) return false;
    loading = true;
    _changed();
    try {
      await prepare();
      final uri = address == null ? null : mediaUri(address);
      if (address != null && uri == null) throw const FormatException('Expected an HTTP(S) address');
      final (bytes, base) = uri == null ? (await _platform.invokeMethod<Uint8List>('pick'), null) : await _fetch(uri);
      if (bytes == null) return false;
      if (guide) {
        if (channels.isEmpty) throw const FormatException('Import the channels first');
        final wanted = {
          for (final channel in channels)
            if (channel.guideId.isNotEmpty) channel.guideId,
        };
        final decoded = await Isolate.run(() => parseGuide(_text(bytes), wanted, DateTime.now()));
        await _write(_sources, decoded, uri?.toString());
      } else {
        final decoded = await Isolate.run(() => parsePlaylist(_text(bytes), base: base));
        final source = IptvSource.imported(uri, decoded, bytes);
        final all = [..._sources];
        final previous = all.indexWhere((item) => item.id == source.id);
        if (previous >= 0) {
          all[previous] = source;
        } else {
          if (all.length >= 12) throw const FormatException('Too many playlists');
          all.add(source);
        }
        final count = all.fold(0, (total, source) => total + source.channels.length);
        if (count > 15000) throw const FormatException('Too many channels in stored playlists');
        await _write(all, _guide, guideAddress);
      }
      return true;
    } finally {
      loading = false;
      _changed();
    }
  }

  Future<void> removeSource(IptvSource source) async {
    if (!parental.canManage) throw const FormatException('Sources require the parental PIN');
    if (loading) return;
    loading = true;
    _changed();
    try {
      await prepare();
      await _write(_sources.where((item) => item.id != source.id).toList(), _guide, guideAddress);
    } finally {
      loading = false;
      _changed();
    }
  }

  Future<void> _loadHistory() async {
    lastId = await _platform.invokeMethod<String>('last');
    recentIds = await _platform.invokeListMethod<String>('history') ?? const [];
  }

  /// Перечитывает историю показа. Нужна после возврата из плеера: нативная
  /// история уже обновилась, а строка «Недавние телеканалы» ещё показывает старый порядок.
  Future<void> refreshHistory() async {
    await _loadHistory();
    _changed();
  }

  static String _text(Uint8List bytes) {
    final compressed = bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
    if (!compressed) return utf8.decode(bytes, allowMalformed: true);
    final output = _BoundedBytes(_limit);
    final sink = gzip.decoder.startChunkedConversion(output);
    sink.add(bytes);
    sink.close();
    return utf8.decode(output.builder.takeBytes(), allowMalformed: true);
  }

  static Future<(Uint8List, Uri)> _fetch(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var current = uri;
      for (var i = 0; i < 5; i++) {
        final request = await client.getUrl(current).timeout(const Duration(seconds: 15));
        request.followRedirects = false;
        final response = await request.close().timeout(const Duration(seconds: 20));
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          final next = location == null ? null : mediaUri(location, current);
          if (next == null || (current.scheme == 'https' && next.scheme != 'https')) {
            throw const FormatException('Invalid redirect');
          }
          await response.drain<void>().timeout(const Duration(seconds: 8));
          current = next;
          continue;
        }
        if (response.statusCode != 200) throw const HttpException('Could not download source');
        if (response.contentLength > _limit) throw const FormatException('Source file is too large');
        final output = _BoundedBytes(_limit);
        await response.timeout(const Duration(seconds: 15)).forEach(output.add).timeout(const Duration(seconds: 75));
        return (output.builder.takeBytes(), current);
      }
      throw const FormatException('Too many redirects');
    } finally {
      client.close(force: true);
    }
  }

  TvSource? get browseSource => TvSource.values.asNameMap()[_prefs.getString('tvBrowseSource')];
  set browseSource(TvSource? source) => unawaited(_prefs.setString('tvBrowseSource', source?.name ?? ''));
  bool get browseFavorites => _prefs.getBool('tvBrowseFavorites') ?? false;
  set browseFavorites(bool value) => unawaited(_prefs.setBool('tvBrowseFavorites', value));
  set browseHistory(bool value) => unawaited(_prefs.setBool('tvBrowseHistory', value));
  String? get browseSelection => _prefs.getString('tvBrowseSelection');
  Future<void> rememberSelection(String key) => _prefs.setString('tvBrowseSelection', key);
  String? preferredSource(String key) => _prefs.getString('tvSource:$key');

  Future<void> preferSource(String key, IptvChannel channel) async {
    await _prefs.setString('tvSource:$key', channel.id);
    _changed();
  }

  Future<void> play(IptvChannel selected, bool english, {List<IptvChannel>? lineup}) async {
    if (parental.blocks(selected.group) || selected.locked) return;
    if (selected.nativeSource != null) {
      if (_broadcastChecked == null) await refreshBroadcast();
      if (await _platform.invokeMethod<bool>('playBroadcast', selected.id) != true) {
        throw PlatformException(code: 'broadcast_unavailable');
      }
      await _loadHistory();
      _changed();
      return;
    }
    final eligible = (lineup ?? _channels).where((item) => item.nativeSource == null && !parental.blocks(item.group));
    final now = DateTime.now();
    final result = await _platform.invokeMethod<String>('play', {
      'channels': [
        for (final item in eligible)
          {
            'id': item.id,
            'name': item.name,
            'url': item.url,
            'hls': item.hls,
            'now': guideFor(item, now).current?.title,
            'next': guideFor(item, now).next?.title,
          },
      ],
      'selected': selected.id,
      'english': english,
    });
    if (result != null) {
      lastId = result;
      await _loadHistory();
      _changed();
    }
  }
}

class _BoundedBytes implements Sink<List<int>> {
  _BoundedBytes(this.limit);
  final int limit;
  final builder = BytesBuilder(copy: false);

  @override
  void add(List<int> bytes) {
    if (builder.length + bytes.length > limit) throw const FormatException('Source file is too large');
    builder.add(bytes);
  }

  @override
  void close() {}
}
