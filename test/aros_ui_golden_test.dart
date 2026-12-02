import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/main_aros.dart' as aros;

import 'aros_live_tv/fixtures.dart';

Future<void> _pumpApp(
  WidgetTester tester, {
  String page = 'HOME',
  bool lineup = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(640, 360));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadProductFonts();
  fakeChannel(
    tester,
    'vysetv/apps',
    (command) => command == 'list' ? fakeAppsReply : 'ok=1\n',
  );
  fakeChannel(tester, 'vysetv/video', (command) => 'render=gpu\nactive=idle\n');
  await tester.pumpWidget(
    aros.VyseArosApp(
      initialPage: page,
      previewLiveSnapshot: lineup ? guideFixture() : null,
      previewNow: previewNow,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('renders the ten-foot home layout', (tester) async {
    await _pumpApp(tester);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_ten_foot_home.png'),
    );
  });

  testWidgets('renders the live programme guide layout', (tester) async {
    await _pumpApp(tester, page: 'GUIDE');
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_live_guide.png'),
    );
  });

  testWidgets('renders the live TV channel list', (tester) async {
    await _pumpApp(tester, page: 'LIVE TV');
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_live_tv.png'),
    );
  });

  testWidgets('renders the apps page', (tester) async {
    await _pumpApp(tester, page: 'APPS');
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_apps.png'),
    );
  });

  testWidgets('renders the settings page', (tester) async {
    await _pumpApp(tester, page: 'SETTINGS');
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_settings.png'),
    );
  });

  testWidgets('renders the empty movies page', (tester) async {
    await _pumpApp(tester, page: 'MOVIES');
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/aros_movies_empty.png'),
    );
  });
}
