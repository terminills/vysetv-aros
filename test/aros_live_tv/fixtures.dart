import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/aros_live_tv/models.dart';
import 'package:vyse_tv/aros_live_tv/repository.dart';

final previewNow = DateTime(2026, 12, 1, 23, 17);

const fakeAppsReply = '''
[netflix]
Name=Netflix
Tagline=Films and series
Colour=#E50914
Logo=M5 3h4l6 12V3h4v18h-4L9 9v12H5z
[youtube]
Name=YouTube
Tagline=Videos and music
Colour=#FF0000
Logo=M8 5v14l11-7z
[plex]
Name=Plex
Tagline=Your own library
Colour=#E5A00D
[twitch]
Name=Twitch
Tagline=Live streams
Colour=#9146FF
Logo=M4 3h16v11l-5 5h-4l-3 3v-3H4z
''';

ByteData textReply(String text) =>
    ByteData.sublistView(Uint8List.fromList(utf8.encode(text)));

String textOf(ByteData? message) => message == null
    ? ''
    : utf8.decode(
        message.buffer.asUint8List(
          message.offsetInBytes,
          message.lengthInBytes,
        ),
      );

/// Answers one native channel with [reply] and records what was sent to it.
List<String> fakeChannel(
  WidgetTester tester,
  String channel,
  String Function(String command) reply,
) {
  final sent = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMessageHandler(channel, (message) async {
    final command = textOf(message);
    sent.add(command);
    return textReply(reply(command));
  });
  addTearDown(() => messenger.setMockMessageHandler(channel, null));
  return sent;
}

/// The product font and, when the SDK has it, the icon font, so text and
/// icons in golden images look as they do on the device.
Future<void> loadProductFonts() async {
  final loader = FontLoader('Go Noto Current-Regular')
    ..addFont(rootBundle.load('assets/fonts/go-noto-current-regular.ttf'));
  await loader.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final icons = File(
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  if (!icons.existsSync()) return;
  final bytes = icons.readAsBytesSync();
  final iconLoader = FontLoader('MaterialIcons')
    ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  await iconLoader.load();
}

ArosLiveTvSnapshot guideFixture() {
  final now = previewNow;
  final base = DateTime(
    now.year,
    now.month,
    now.day,
    now.hour,
    now.minute < 30 ? 0 : 30,
  ).toUtc();
  const channels = <ArosChannel>[
    ArosChannel(
      id: '7.1',
      name: 'News 7',
      group: 'Antenna',
      streamAddress: 'test:news',
      sourceName: 'Living room antenna',
    ),
    ArosChannel(
      id: '7.2',
      name: 'WeatherNow',
      group: 'Antenna',
      streamAddress: 'test:weather',
      sourceName: 'Living room antenna',
    ),
    ArosChannel(
      id: '15.1',
      name: 'Metro One',
      group: 'Internet',
      streamAddress: 'test:metro',
      sourceName: 'Internet channels',
    ),
    ArosChannel(
      id: '15.4',
      name: 'Retro Television',
      group: 'Internet',
      streamAddress: 'test:retro',
      sourceName: 'Internet channels',
    ),
    ArosChannel(
      id: '22.1',
      name: 'Public TV',
      group: 'Antenna',
      streamAddress: 'test:public',
      sourceName: 'Living room antenna',
    ),
  ];
  final titles = <List<String>>[
    ['Local News', 'Evening Report', 'News at Midnight'],
    ['Local Forecast', 'Storm Watch', 'Weather Overnight'],
    ['City Stories', 'Metro Tonight', 'Late Show'],
    ['Classic Comedy', 'The Detectives', 'Retro Cinema'],
    ['Nature', 'World View', 'Arts & Culture'],
  ];
  final programmes = <ArosGuideProgramme>[];
  for (var channel = 0; channel < channels.length; channel++) {
    for (var slot = 0; slot < 3; slot++) {
      programmes.add(
        ArosGuideProgramme(
          channelId: channels[channel].id,
          title: titles[channel][slot],
          start: base.add(Duration(minutes: slot * 30)),
          stop: base.add(Duration(minutes: (slot + 1) * 30)),
        ),
      );
    }
  }
  return ArosLiveTvSnapshot(
    source: const ArosPlaylistSource(
      name: 'My channels',
      playlistAddress: 'test:lineup',
      kind: 'hdhomerun',
    ),
    channels: channels,
    guide: ArosGuide(
      programmes: programmes,
      channelNames: {for (final channel in channels) channel.id: channel.name},
    ),
  );
}
