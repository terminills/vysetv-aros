import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/aros_live_tv/models.dart';
import 'package:vyse_tv/aros_live_tv/repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HDHomeRun discovery packet matches the documented wire frame', () {
    expect(
      hdhomerunDiscoveryRequest()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join(),
      '00020006010400000001393077e7',
    );
  });

  test('local playlist and XMLTV source load and persist together', () async {
    final root = await Directory.systemTemp.createTemp('vysetv-aros-iptv-');
    addTearDown(() => root.delete(recursive: true));
    final playlist = File('${root.path}/channels.m3u');
    final guide = File('${root.path}/guide.xml');
    final settings = File('${root.path}/sources.json');
    await playlist.writeAsString('''
#EXTM3U
#EXTINF:-1 tvg-id="one" group-title="Test",Channel One
http://example.test/one.m3u8
''');
    await guide.writeAsString('''
<tv><channel id="one"><display-name>Channel One</display-name></channel>
<programme start="20261130120000 +0000" stop="20261130130000 +0000" channel="one"><title>Test Programme</title></programme></tv>
''');
    final repository = ArosLiveTvRepository(settingsPath: settings.path);
    final source = ArosPlaylistSource(
      name: 'Test TV',
      playlistAddress: playlist.path,
      guideAddress: guide.path,
    );

    final snapshot = await repository.load(source);
    final restored = await repository.loadSavedSource();

    expect(snapshot.channels.single.name, 'Channel One');
    expect(snapshot.guide.scheduleFor(snapshot.channels.single), hasLength(1));
    expect(restored?.name, 'Test TV');
    expect(restored?.playlistAddress, playlist.path);
    expect(restored?.guideAddress, guide.path);
  });

  test(
    'HDHomeRun lineup and cloud guide use the shared channel model',
    () async {
      final root = await Directory.systemTemp.createTemp('vysetv-aros-hdhr-');
      addTearDown(() => root.delete(recursive: true));
      final lineup = File('${root.path}/lineup.json');
      final guide = File('${root.path}/guide.json');
      await lineup.writeAsString('''
[{"GuideNumber":"3.1","GuideName":"WEAR","VideoCodec":"MPEG2","URL":"http://192.0.2.4:5004/auto/v3.1"},{"GuideNumber":"103.1","GuideName":"WEAR","VideoCodec":"HEVC","URL":"http://192.0.2.4:5004/auto/v103.1"}]
''');
      await guide.writeAsString('''
[{"GuideNumber":"3.1","GuideName":"WEARDT","Guide":[{"StartTime":1796050800,"EndTime":1796054400,"Title":"Live News","Synopsis":"Local headlines"}]}]
''');
      final repository = ArosLiveTvRepository(
        settingsPath: '${root.path}/sources.json',
      );

      final snapshot = await repository.load(
        ArosPlaylistSource(
          name: 'HDHomeRun FLEX 4K',
          playlistAddress: lineup.path,
          guideAddress: guide.path,
          kind: 'hdhomerun',
        ),
      );

      expect(snapshot.channels, hasLength(2));
      expect(snapshot.channels.first.name, '3.1  WEAR');
      expect(snapshot.channels.first.group, 'Antenna');
      expect(snapshot.channels.last.group, 'NextGen TV');
      expect(
        snapshot.guide.scheduleFor(snapshot.channels.first).single.title,
        'Live News',
      );
    },
  );

  test('URL playlists use the native AROS network channel', () async {
    final root = await Directory.systemTemp.createTemp('vysetv-aros-net-');
    addTearDown(() => root.delete(recursive: true));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('vysetv/network', (message) async {
      expect(
        utf8.decode(message!.buffer.asUint8List()),
        'http://tuner.test/lineup.m3u',
      );
      return ByteData.sublistView(
        Uint8List.fromList(
          utf8.encode(
            'OK\n#EXTM3U\n#EXTINF:-1 tvg-id="native",Native TV\n'
            'http://tuner.test/live/native\n',
          ),
        ),
      );
    });
    addTearDown(() => messenger.setMockMessageHandler('vysetv/network', null));
    final repository = ArosLiveTvRepository(
      settingsPath: '${root.path}/sources.json',
    );

    final snapshot = await repository.load(
      const ArosPlaylistSource(
        name: 'Native network',
        playlistAddress: 'http://tuner.test/lineup.m3u',
      ),
    );

    expect(snapshot.channels.single.name, 'Native TV');
  });
}
