import 'package:flauncher/lite_tv/iptv/catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('groups matching names across TV sources and keeps distinct guide identities', () {
    const iptv = IptvChannel(id: 'iptv', name: 'Station 1', url: 'https://example.test/live', guideId: 's1');
    final yaos = IptvChannel.fromBroadcast({
      'id': 'tif:input:42',
      'name': ' station  1 ',
      'kind': 'yaos',
      'number': '7',
      'blocked': false,
      'available': true,
    });
    expect(yaos.nativeSource, TvSource.yaos);
    expect(yaos.number, '7');
    expect(yaos.available, true);
    expect(yaos.url, isEmpty);
    expect(groupTvChannels([iptv, yaos]).values.single, [iptv, yaos]);

    const other = IptvChannel(id: 'regional', name: 'Station 1', url: 'https://example.test/region', guideId: 's2');
    expect(groupTvChannels([iptv, other, yaos]).length, 3);
  });
  test('imports M3U channel metadata, relative addresses and duplicate URLs', () {
    final channels = parsePlaylist('''#EXTM3U
#EXTINF:-1 tvg-id="weather" tvg-logo="logos/sky.png" group-title="Live, local",Local Weather
live.m3u8
#EXTINF:-1,Duplicate
live.m3u8
#EXTINF:-1,Local file
file:///secret
#EXTINF:-1,Radio
#EXTGRP:Music
https://radio.example.test:443/listen
''', base: Uri.parse('https://example.test/tv/catalog.m3u'));
    expect(channels.map((channel) => channel.name), ['Local Weather', 'Radio']);
    expect(channels.first.group, 'Live, local');
    expect(channels.first.logo, 'https://example.test/tv/logos/sky.png');
    expect(channels.first.guideId, 'weather');
    expect(channels.last.group, 'Music');
    expect(IptvChannel.fromJson(channels.first.toJson()).url, channels.first.url);
  });

  test('a direct HLS source plays as a single channel, independent of its path suffix', () {
    const content = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=104000\nlow.m3u8';
    final uri = Uri.parse('https://example.test/live?stream=1');
    final channel = parsePlaylist(content, base: uri).single;
    expect(channel.hls, isTrue);
    expect(channel.url, uri.toString());
    expect(channel.id, isNot(contains('stream')));
    expect(() => parsePlaylist(content), throwsFormatException);
  });

  test('XMLTV maps current and next programmes using time-zone offsets and known IDs', () {
    final now = DateTime.utc(2026, 11, 28, 12, 5);
    final guide = parseGuide(
      '''<tv>
      <programme channel="one" start="20261128130000 +0100" stop="20261128133000 +0100"><title>Current &amp; live</title></programme>
      <programme channel="one" start="20261128073000 -0500" stop="20261128080000 -0500"><title>Next</title></programme>
      <programme channel="one" start="20261128126100" stop="20261128143000"><title>Invalid</title></programme>
      <programme channel="two" start="20261128120000 +0000" stop="20261128121500 +0000"><title>Unrelated</title></programme>
      </tv>''',
      {'one'},
      now,
    );
    expect(guide.keys, ['one']);
    expect(guide['one'], hasLength(2));
    final current = schedule(guide['one']!, now);
    expect(current.current?.title, 'Current & live');
    expect(current.next?.title, 'Next');
    expect(schedule(guide['one']!, DateTime.utc(2026, 11, 28, 14)).current, isNull);
  });
}
