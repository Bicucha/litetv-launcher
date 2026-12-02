import 'package:flauncher/lite_tv/iptv/catalog.dart';
import 'dart:convert';

import 'package:flauncher/lite_tv/iptv/library.dart';
import 'package:flauncher/lite_tv/iptv/parental.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('migrates the first catalogue and deduplicates combined playlists by channel ID', () {
    final one = parsePlaylist('#EXTM3U\n#EXTINF:-1 tvg-name="Primer TV",Первый канал\nhttps://unit.test/one.m3u8');
    final two = parsePlaylist(
      '#EXTM3U\n#EXTINF:-1,Duplicate\nhttps://unit.test/one.m3u8\n#EXTINF:-1,Second\nhttps://unit.test/two.m3u8',
    );
    final old = readSources({
      'channels': [for (final channel in one) channel.toJson()],
      'playlist': 'https://unit.test/playlist.m3u',
    });
    final selected = IptvSource.imported(Uri.parse('https://unit.test/other.m3u'), two, const []);
    final catalog = combineSources([...old, selected]);
    expect(catalog.map((channel) => channel.name), ['Первый канал', 'Second']);
    expect(matchesChannel(catalog.first, 'pervyy'), isTrue);
    expect(matchesChannel(catalog.first, 'primer'), isTrue);
  });

  test('discards the retired starter cache and filter on upgrade', () async {
    SharedPreferences.setMockInitialValues({
      'starter_camara_feed': 'https://unit.test/old.m3u8',
      'starter_russian_feeds': jsonEncode({'old': 'https://unit.test/old.m3u8'}),
      'tvBrowseSource': 'playlist',
    });
    final library = IptvLibrary(await SharedPreferences.getInstance());
    addTearDown(library.dispose);
    expect(library.channels, isEmpty);
    expect(library.browseSource, isNull);
  });

  test('retains the last catalog after a provider failure and retries without waiting for the TTL', () async {
    final saved = [
      {'id': 'tif:1', 'name': 'Station', 'kind': 'yaos', 'number': '1', 'available': true},
    ];
    SharedPreferences.setMockInitialValues({'tvBroadcastSnapshot': jsonEncode(saved)});
    final prefs = await SharedPreferences.getInstance();
    final library = IptvLibrary(prefs);
    addTearDown(library.dispose);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.litetv.launcher/iptv');
    int queries = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'history') return <String>[];
      if (call.method != 'broadcastChannels') return null;
      if (++queries == 1) throw PlatformException(code: 'broadcast_unavailable');
      return saved;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await library.refreshBroadcast();
    expect(library.channels.any((channel) => channel.id == 'tif:1'), isTrue);
    expect(prefs.getString('tvBroadcastSnapshot'), jsonEncode(saved));
    await library.refreshBroadcast();
    await library.refreshBroadcast();
    expect(queries, 2);
  });

  test('requires unlocking a stored category PIN before editing sources or the policy', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final policy = ParentalPolicy(prefs);
    expect(await policy.save('7863', {'Restricted'}), isTrue);
    expect(prefs.getStringList('iptv_parental'), isNot(contains('7863')));
    expect(policy.blocks('Restricted'), isTrue);
    expect(policy.blocks('Public'), isFalse);
    expect(await policy.save('7534', {'Other'}), isFalse);
    expect(policy.unlock('1234'), isFalse);
    expect(policy.unlock('7863'), isTrue);
    expect(policy.canManage, isTrue);
    expect(ParentalPolicy(prefs).blocks('Restricted'), isTrue);
  });
}
