import 'dart:convert';

import 'package:flutter/services.dart';

import 'models.dart';

Future<String> _exchange(
  BinaryMessenger? messenger,
  String channel,
  String command,
) async {
  try {
    final request = Uint8List.fromList(utf8.encode(command));
    final response =
        await (messenger ?? ServicesBinding.instance.defaultBinaryMessenger)
            .send(channel, ByteData.sublistView(request));
    if (response == null || response.lengthInBytes == 0) return '';
    return utf8.decode(
      response.buffer.asUint8List(
        response.offsetInBytes,
        response.lengthInBytes,
      ),
      allowMalformed: true,
    );
  } on Object {
    // A runner without this channel behaves like one that replied nothing.
    return '';
  }
}

class ArosAppsRepository {
  ArosAppsRepository({this.messenger});

  static const channel = 'vysetv/apps';

  final BinaryMessenger? messenger;

  Future<List<ArosApp>> list() async =>
      parseArosApps(await _exchange(messenger, channel, 'list'));

  Future<ArosAppLaunchResult> launch(String id) async =>
      parseArosAppLaunch(await _exchange(messenger, channel, 'launch:$id'));
}

class ArosVideoRepository {
  ArosVideoRepository({this.messenger});

  static const channel = 'vysetv/video';

  final BinaryMessenger? messenger;

  Future<ArosVideoSettings?> query() async =>
      parseArosVideoSettings(await _exchange(messenger, channel, 'query'));

  Future<ArosVideoSettings?> setRender(ArosVideoRender render) async =>
      parseArosVideoSettings(
        await _exchange(messenger, channel, 'set-render:${render.name}'),
      );
}
