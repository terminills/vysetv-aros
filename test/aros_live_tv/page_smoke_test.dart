import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/main_aros.dart' as aros;

import 'fixtures.dart';

const _railLabels = <String>[
  'Home',
  'Live TV',
  'Guide',
  'Movies',
  'Shows',
  'Apps',
  'My Media',
  'Settings',
];

/// Whether the control that shows [label] holds the focus ring.
bool _focused(WidgetTester tester, Finder label) =>
    Focus.of(tester.element(label)).hasPrimaryFocus;

/// The rail entry, as opposed to a page title or tile with the same words.
Finder _rail(String label) => find.text(label).first;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<List<String>> _pumpApp(
  WidgetTester tester, {
  String page = 'HOME',
  bool lineup = false,
  String apps = fakeAppsReply,
  Size size = const Size(640, 360),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadProductFonts();
  final sent = fakeChannel(
    tester,
    'vysetv/apps',
    (command) => command == 'list' ? apps : 'ok=1\n',
  );
  await tester.pumpWidget(
    aros.VyseArosApp(
      initialPage: page,
      previewLiveSnapshot: lineup ? guideFixture() : null,
      previewNow: previewNow,
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

void main() {
  testWidgets('the rail lists the pages in order with plain names', (
    tester,
  ) async {
    await _pumpApp(tester, lineup: true);

    final tops = [
      for (final label in _railLabels) tester.getTopLeft(_rail(label)).dy,
    ];
    expect(tops, orderedEquals([...tops]..sort()));
    for (final label in _railLabels) {
      expect(tester.getTopLeft(_rail(label)).dx, lessThan(104));
    }
    for (final gone in <String>[
      'MUSIC',
      'Music',
      'LIBRARY',
      'Library',
      'AROS RC',
      'NETWORK TUNER',
      'LIBRARY TEST',
      'PLAYLISTS',
      'ALL SOURCES',
      'M3U / IPTV',
      'IPTV source',
    ]) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.textContaining('VyseTV'), findsNothing);
    expect(find.textContaining('ource'), findsNothing);
  });

  testWidgets('home shows apps, what is on now and my media', (tester) async {
    await _pumpApp(tester, lineup: true);

    expect(find.text('On now'), findsOneWidget);
    expect(find.text('Netflix'), findsOneWidget);
    expect(find.text('News 7'), findsOneWidget);
    expect(find.text('Local News'), findsOneWidget);
    expect(find.text('Videos on this computer'), findsOneWidget);
    expect(_focused(tester, find.text('Watch live TV').last), isTrue);
  });

  testWidgets('home hides rows that have nothing in them', (tester) async {
    await _pumpApp(tester, apps: '');

    expect(find.text('On now'), findsNothing);
    expect(find.text('Apps'), findsOneWidget); // only the rail entry
    expect(find.text('Videos on this computer'), findsOneWidget);
  });

  testWidgets('arrow keys move from the rail into the home rows and back', (
    tester,
  ) async {
    await _pumpApp(tester, lineup: true);

    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focused(tester, _rail('Home')), isTrue);

    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, _rail('Live TV')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_focused(tester, _rail('Home')), isTrue);

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('Watch live TV').last), isTrue);

    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('Netflix')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('YouTube')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('WeatherNow')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('Videos on this computer')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_focused(tester, find.text('Netflix')), isTrue);

    // Left at the start of a row goes to the rail; Right comes back to the
    // same tile.
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focused(tester, _rail('Home')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('Netflix')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long row scrolls sideways to keep the focused tile in view', (
    tester,
  ) async {
    final many = StringBuffer();
    for (var index = 1; index <= 9; index++) {
      many.writeln('[app$index]\nName=App $index');
    }
    await _pumpApp(tester, apps: many.toString());

    await _press(tester, LogicalKeyboardKey.arrowDown);
    for (var index = 1; index < 9; index++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }

    expect(_focused(tester, find.text('App 9')), isTrue);
    final tile = tester.getRect(find.text('App 9'));
    expect(tile.left, greaterThanOrEqualTo(104));
    expect(tile.right, lessThanOrEqualTo(640));
  });

  testWidgets('the apps page shows the native apps and launches by id', (
    tester,
  ) async {
    // The native side answers a launch only when the test lets it.
    var answer = Completer<void>();
    final sent = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMessageHandler('vysetv/apps', (message) async {
      final command = textOf(message);
      sent.add(command);
      if (command == 'list') return textReply(fakeAppsReply);
      await answer.future;
      return textReply(
        command == 'launch:plex'
            ? 'ok=0\nerror=It is not installed on this computer.\n'
            : 'ok=1\n',
      );
    });
    addTearDown(() => messenger.setMockMessageHandler('vysetv/apps', null));
    await tester.binding.setSurfaceSize(const Size(640, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await loadProductFonts();
    await tester.pumpWidget(
      aros.VyseArosApp(initialPage: 'APPS', previewNow: previewNow),
    );
    await tester.pumpAndSettle();

    for (final name in ['Netflix', 'YouTube', 'Plex', 'Twitch']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('Films and series'), findsOneWidget);
    expect(find.text('P'), findsOneWidget); // no logo: first letter
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('Netflix')), isTrue);

    await _press(tester, LogicalKeyboardKey.enter);
    expect(sent, ['list', 'launch:netflix']);
    expect(find.text('Opening Netflix…'), findsOneWidget);
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Netflix…'), findsNothing);
    expect(find.textContaining('could not'), findsNothing);

    answer = Completer<void>();
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('Plex')), isTrue);
    await _press(tester, LogicalKeyboardKey.select);
    expect(sent.last, 'launch:plex');
    expect(find.text('Opening Plex…'), findsOneWidget);
    answer.complete();
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Plex could not be opened. It is not installed on this computer.',
      ),
      findsOneWidget,
    );

    answer = Completer<void>()..complete();
    await tester.tap(find.text('Twitch'));
    await tester.pumpAndSettle();
    expect(sent.last, 'launch:twitch');
  });

  testWidgets('the apps page says so when there are no apps', (tester) async {
    await _pumpApp(tester, page: 'APPS', apps: '');

    expect(find.text('No apps yet'), findsOneWidget);
    // Nothing to select on the page, so the ring stays on the rail.
    expect(_focused(tester, _rail('Apps')), isTrue);
  });

  testWidgets('Back leaves the apps page and restores focus', (tester) async {
    await _pumpApp(tester);

    await _press(tester, LogicalKeyboardKey.arrowLeft);
    for (var step = 0; step < 5; step++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_focused(tester, _rail('Apps')), isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Films and series'), findsOneWidget);
    expect(_focused(tester, find.text('Netflix')), isTrue);

    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.text('Films and series'), findsNothing);
    expect(find.text('Watch live TV'), findsWidgets);
    expect(_focused(tester, _rail('Apps')), isTrue);

    // Opened from a tile on Home, Back returns to that tile.
    await _press(tester, LogicalKeyboardKey.arrowUp);
    for (var step = 0; step < 4; step++) {
      await _press(tester, LogicalKeyboardKey.arrowUp);
    }
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('Videos on this computer')), isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Sample video'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.backspace);
    expect(find.text('Sample video'), findsNothing);
    expect(_focused(tester, find.text('Videos on this computer')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('movies and shows are honest about being empty', (tester) async {
    await _pumpApp(tester, page: 'MOVIES');
    expect(find.text('No movies yet'), findsOneWidget);
    expect(
      find.text('Movies from your apps and from My Media will show up here.'),
      findsOneWidget,
    );

    await tester.tap(_rail('Shows'));
    await tester.pumpAndSettle();
    expect(find.text('No shows yet'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Films and series'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.text('No shows yet'), findsOneWidget);
  });

  testWidgets('the guide is driven with arrows and Enter plays a channel', (
    tester,
  ) async {
    final played = fakeChannel(tester, 'vysetv/player', (_) => '');
    await _pumpApp(tester, page: 'GUIDE', lineup: true);

    expect(find.text('Guide'), findsNWidgets(2));
    expect(find.text('11:00 PM'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('11:30 PM'), findsOneWidget);
    expect(find.text('11:00 PM'), findsNothing);
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.text('11:00 PM'), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.enter);
    expect(played, ['play-uri:test:weather']);
    expect(find.text('NOW PLAYING'), findsOneWidget);
    expect(_focused(tester, find.text('Full screen')), isTrue);

    await _press(tester, LogicalKeyboardKey.escape);
    expect(played.last, 'stop');
    expect(find.text('NOW PLAYING'), findsNothing);
    expect(find.text('Guide'), findsNWidgets(2));

    // At the present, Left leaves the grid for the rail.
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focused(tester, _rail('Guide')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live TV lists channels and offers to add them when empty', (
    tester,
  ) async {
    await _pumpApp(tester, page: 'LIVE TV');
    expect(find.text('No channels yet'), findsOneWidget);
    expect(find.text('Add channels to begin.'), findsOneWidget);
    expect(_focused(tester, find.text('Antenna')), isTrue);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused(tester, find.text('Add channels')), isTrue);

    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Channel list address'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.text('Channel list address'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings offer how video is drawn and remember the choice', (
    tester,
  ) async {
    final sent = fakeChannel(
      tester,
      'vysetv/video',
      (command) => command == 'query'
          ? 'render=gpu\nactive=idle\n'
          : 'render=cpu\nactive=idle\nsaved=1\n',
    );
    await _pumpApp(tester, page: 'SETTINGS');

    expect(find.text('Draw video with'), findsOneWidget);
    expect(
      find.text('Changes apply to the next thing you play.'),
      findsOneWidget,
    );
    expect(sent, ['query']);
    expect(_focused(tester, find.text('Graphics card').first), isTrue);

    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(tester, find.text('Processor').first), isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(sent, ['query', 'set-render:cpu']);
    expect(find.text('Saved.'), findsOneWidget);

    // Every option below can be reached with the arrow keys.
    for (var step = 0; step < 9; step++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(
      _focused(
        tester,
        find.text('Works on every computer, but menus may feel slower.'),
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  for (final size in const <Size>[
    Size(420, 240),
    Size(640, 360),
    Size(800, 600),
    Size(1920, 1080),
    Size(3840, 2160),
  ]) {
    testWidgets('every page fits a ${size.width.round()}x'
        '${size.height.round()} window', (tester) async {
      await _pumpApp(tester, lineup: true, size: size);

      for (final label in _railLabels) {
        await tester.tap(_rail(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: label);
      }
      // Laid out on at least 640x360, then scaled to fill the window.
      final canvas = tester.getSize(find.byType(Scaffold));
      expect(canvas.width, greaterThanOrEqualTo(639.9));
      expect(canvas.height, greaterThanOrEqualTo(359.9));
      final frame = tester.getRect(find.byType(Scaffold));
      expect(frame.width, closeTo(size.width, .5));
      expect(frame.height, closeTo(size.height, .5));
      final rail = tester.getRect(_rail('Settings'));
      expect(rail.bottom, lessThanOrEqualTo(size.height));
    });
  }
}
