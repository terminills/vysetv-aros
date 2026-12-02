import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/aros_live_tv/models.dart';
import 'package:vyse_tv/aros_live_tv/repository.dart';
import 'package:vyse_tv/main_aros.dart' as aros;

final _previewNow = DateTime(2026, 12, 1, 23, 17);

void main() {
  testWidgets('renders the ten-foot home layout', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 360));
    await _loadProductFont();
    await tester.pumpWidget(aros.VyseArosApp(previewNow: _previewNow));
    await tester.pump();

    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_ten_foot_home.png'),
    );
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('renders the live programme guide layout', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 360));
    await _loadProductFont();
    await tester.pumpWidget(
      aros.VyseArosApp(
        initialPage: 'LIVE TV',
        previewLiveSnapshot: _guideFixture(),
        previewNow: _previewNow,
      ),
    );
    await tester.pump();

    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_live_guide.png'),
    );
    await tester.binding.setSurfaceSize(null);
  });
}

Future<void> _loadProductFont() async {
  final loader = FontLoader('Go Noto Current-Regular')
    ..addFont(rootBundle.load('assets/fonts/go-noto-current-regular.ttf'));
  await loader.load();
}

ArosLiveTvSnapshot _guideFixture() {
  final now = _previewNow;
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
      sourceName: 'HDHomeRun FLEX 4K',
    ),
    ArosChannel(
      id: '7.2',
      name: 'WeatherNow',
      group: 'Antenna',
      streamAddress: 'test:weather',
      sourceName: 'HDHomeRun FLEX 4K',
    ),
    ArosChannel(
      id: '15.1',
      name: 'Metro One',
      group: 'IPTV',
      streamAddress: 'test:metro',
      sourceName: 'IPTV-org',
    ),
    ArosChannel(
      id: '15.4',
      name: 'Retro Television',
      group: 'IPTV',
      streamAddress: 'test:retro',
      sourceName: 'IPTV-org',
    ),
    ArosChannel(
      id: '22.1',
      name: 'Public TV',
      group: 'Antenna',
      streamAddress: 'test:public',
      sourceName: 'HDHomeRun FLEX 4K',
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
      name: 'Unified guide',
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
