import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/aros_live_tv/models.dart';
import 'package:vyse_tv/aros_live_tv/parsers.dart';

void main() {
  test('M3U parser retains channel identity, group, logo and stream', () {
    const text = '''
#EXTM3U
#EXTINF:-1 tvg-id="news.us" tvg-name="News HD" tvg-logo="http://img/news.png" group-title="News",Local News
http://tv.example/live/news.m3u8
#EXTINF:-1 tvg-id='sports.us' group-title='Sports',Arena
#EXTGRP:Regional Sports
udp://@239.1.1.1:5000
''';

    final channels = const ArosM3uParser().parse(text);

    expect(channels, hasLength(2));
    expect(channels.first.id, 'news.us');
    expect(channels.first.name, 'Local News');
    expect(channels.first.group, 'News');
    expect(channels.first.logoAddress, 'http://img/news.png');
    expect(channels.first.streamAddress, 'http://tv.example/live/news.m3u8');
    expect(channels.last.group, 'Regional Sports');
    expect(channels.last.streamAddress, 'udp://@239.1.1.1:5000');
  });

  test('XMLTV parser maps now and next programmes by tvg-id', () {
    const text = '''
<tv>
  <channel id="news.us"><display-name>Local News</display-name></channel>
  <programme start="20261130120000 +0000" stop="20261130123000 +0000" channel="news.us">
    <title>Midday &amp; Weather</title><desc>Headlines</desc>
  </programme>
  <programme start="20261130123000 +0000" stop="20261130130000 +0000" channel="news.us">
    <title>Community Desk</title>
  </programme>
</tv>
''';
    const channel = ArosChannel(
      id: 'news.us',
      name: 'Local News',
      streamAddress: 'http://example/live.m3u8',
    );

    final guide = const ArosXmltvParser().parse(text);
    final schedule = guide.scheduleFor(channel);

    expect(schedule, hasLength(2));
    expect(schedule.first.title, 'Midday & Weather');
    expect(schedule.first.isOnAt(DateTime.utc(2026, 11, 30, 12, 15)), isTrue);
    expect(schedule.last.title, 'Community Desk');
  });

  test('XMLTV falls back to display-name when playlist lacks tvg-id', () {
    const text = '''
<tv>
  <channel id="42"><display-name>Channel Forty Two</display-name></channel>
  <programme start="20261130120000 -0600" stop="20261130130000 -0600" channel="42">
    <title>Local Hour</title>
  </programme>
</tv>
''';
    const channel = ArosChannel(
      name: 'Channel Forty Two',
      streamAddress: 'Work:TV/channel.ts',
    );

    final schedule = const ArosXmltvParser().parse(text).scheduleFor(channel);

    expect(schedule.single.title, 'Local Hour');
    expect(schedule.single.start, DateTime.utc(2026, 11, 30, 18));
  });
}
