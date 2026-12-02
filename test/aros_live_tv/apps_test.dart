import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/aros_apps/models.dart';
import 'package:vyse_tv/aros_apps/repository.dart';

import 'fixtures.dart';

class _FakeMessenger implements BinaryMessenger {
  _FakeMessenger(this.reply);

  final String? Function(String channel, String command) reply;
  final sent = <(String, String)>[];

  @override
  Future<ByteData?>? send(String channel, ByteData? message) async {
    final command = textOf(message);
    sent.add((channel, command));
    final text = reply(channel, command);
    return text == null ? null : textReply(text);
  }

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) async {}

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {}
}

void main() {
  group('app list parsing', () {
    test('reads every field of each block', () {
      final apps = parseArosApps(fakeAppsReply);

      expect(apps.map((app) => app.id), [
        'netflix',
        'youtube',
        'plex',
        'twitch',
      ]);
      expect(apps.first.name, 'Netflix');
      expect(apps.first.tagline, 'Films and series');
      expect(apps.first.colour, 0xffe50914);
      expect(apps.first.logoPath, 'M5 3h4l6 12V3h4v18h-4L9 9v12H5z');
      expect(apps.first.logoSvg, contains('viewBox="0 0 24 24"'));
      expect(
        apps.first.logoSvg,
        contains('d="M5 3h4l6 12V3h4v18h-4L9 9v12H5z"'),
      );
      expect(apps[2].logoSvg, isNull);
      expect(apps[2].initial, 'P');
    });

    test('an empty reply means no apps', () {
      expect(parseArosApps(''), isEmpty);
      expect(parseArosApps('\n\n  \n'), isEmpty);
    });

    test('missing keys fall back and unknown keys are ignored', () {
      final apps = parseArosApps('[radio]\nFuture=1\r\n[tv]\r\nName=TV\r\n');

      expect(apps, hasLength(2));
      expect(apps.first.name, 'radio');
      expect(apps.first.tagline, '');
      expect(apps.first.colour, ArosApp.defaultColour);
      expect(apps.first.initial, 'R');
      expect(apps.last.name, 'TV');
    });

    test('garbled input never throws and keeps what is usable', () {
      final apps = parseArosApps(
        'Name=Orphan\n'
        'noise without a block\n'
        '[]\nName=Nameless\n'
        '[ok]\nName=Works\nColour=not-a-colour\n=novalue\nLogo=M0 0"/><script>\n'
        '[ok]\nName=Duplicate\n'
        '[unterminated\nName=Still part of ok\n'
        '\u0000\u0001�',
      );

      expect(apps, hasLength(1));
      expect(apps.single.id, 'ok');
      expect(apps.single.colour, ArosApp.defaultColour);
      expect(apps.single.logoPath, '');
    });
  });

  group('apps channel', () {
    test('list asks the native side and parses the reply', () async {
      final messenger = _FakeMessenger((_, _) => fakeAppsReply);
      final apps = await ArosAppsRepository(messenger: messenger).list();

      expect(messenger.sent, [('vysetv/apps', 'list')]);
      expect(apps, hasLength(4));
    });

    test('a runner without the channel yields an empty list', () async {
      expect(
        await ArosAppsRepository(messenger: _FakeMessenger((_, _) => null))
            .list(),
        isEmpty,
      );
      expect(
        await ArosAppsRepository(messenger: _FakeMessenger((_, _) => ''))
            .list(),
        isEmpty,
      );
    });

    test('launch sends the id and reports the outcome', () async {
      final messenger = _FakeMessenger(
        (_, command) => command == 'launch:netflix'
            ? 'ok=1\n'
            : 'ok=0\nerror=It is not installed.\n',
      );
      final repository = ArosAppsRepository(messenger: messenger);

      final good = await repository.launch('netflix');
      final bad = await repository.launch('plex');

      expect(messenger.sent.map((entry) => entry.$2), [
        'launch:netflix',
        'launch:plex',
      ]);
      expect(good.ok, isTrue);
      expect(bad.ok, isFalse);
      expect(bad.error, 'It is not installed.');
    });

    test('no reply to a launch counts as a failure', () async {
      final result = await ArosAppsRepository(
        messenger: _FakeMessenger((_, _) => null),
      ).launch('netflix');

      expect(result.ok, isFalse);
      expect(result.error, '');
    });
  });

  group('video channel', () {
    test('query and set-render use the documented commands', () async {
      final messenger = _FakeMessenger(
        (_, command) => command == 'query'
            ? 'render=gpu\nactive=idle\n'
            : 'render=cpu\nactive=gpu\nsaved=1\n',
      );
      final repository = ArosVideoRepository(messenger: messenger);

      final before = await repository.query();
      final after = await repository.setRender(ArosVideoRender.cpu);

      expect(messenger.sent, [
        ('vysetv/video', 'query'),
        ('vysetv/video', 'set-render:cpu'),
      ]);
      expect(before?.render, ArosVideoRender.gpu);
      expect(before?.active, 'idle');
      expect(before?.saved, isNull);
      expect(after?.render, ArosVideoRender.cpu);
      expect(after?.active, 'gpu');
      expect(after?.saved, isTrue);
    });

    test('an empty or unknown reply carries no setting', () async {
      expect(
        await ArosVideoRepository(messenger: _FakeMessenger((_, _) => null))
            .query(),
        isNull,
      );
      expect(parseArosVideoSettings('render=maybe\n'), isNull);
    });
  });
}
