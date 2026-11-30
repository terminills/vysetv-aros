import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

class ArosRecentPlay {
  const ArosRecentPlay({
    required this.name,
    required this.streamAddress,
    required this.sourceName,
    required this.playedAt,
  });

  final String name;
  final String streamAddress;
  final String sourceName;
  final DateTime playedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'streamAddress': streamAddress,
    'sourceName': sourceName,
    'playedAt': playedAt.toUtc().toIso8601String(),
  };

  factory ArosRecentPlay.fromJson(Map<String, Object?> json) => ArosRecentPlay(
    name: json['name'] as String? ?? 'Live channel',
    streamAddress: json['streamAddress'] as String? ?? '',
    sourceName: json['sourceName'] as String? ?? 'Live TV',
    playedAt:
        DateTime.tryParse(json['playedAt'] as String? ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
}

class ArosPlaybackHistory {
  ArosPlaybackHistory({this.path});

  final String? path;

  Future<List<ArosRecentPlay>> load() async {
    for (final candidate in _candidates) {
      try {
        final file = File(candidate);
        if (!await file.exists()) continue;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! List) continue;
        final entries =
            decoded
                .whereType<Map>()
                .map(
                  (item) => ArosRecentPlay.fromJson(
                    item.map((key, value) => MapEntry(key.toString(), value)),
                  ),
                )
                .where((item) => item.streamAddress.isNotEmpty)
                .toList()
              ..sort((a, b) => b.playedAt.compareTo(a.playedAt));
        return entries.take(12).toList();
      } on Object {
        // A corrupt or unavailable history must never prevent startup.
      }
    }
    return const <ArosRecentPlay>[];
  }

  Future<List<ArosRecentPlay>> record(ArosRecentPlay entry) async {
    final current = await load();
    final updated = <ArosRecentPlay>[
      entry,
      ...current.where((item) => item.streamAddress != entry.streamAddress),
    ].take(12).toList();
    for (final candidate in _candidates) {
      try {
        if (!await _isWritable(candidate)) continue;
        final separator = candidate.lastIndexOf('/');
        if (separator > candidate.indexOf(':')) {
          await Directory(candidate.substring(0, separator))
              .create(recursive: true);
        }
        await File(candidate).writeAsString(
          jsonEncode(updated.map((item) => item.toJson()).toList()),
          flush: true,
        );
        break;
      } on Object {
        // Try the next writable location (normally T: on read-only media).
      }
    }
    return updated;
  }

  Future<bool> _isWritable(String candidate) async {
    if (Platform.operatingSystem != 'aros') return true;
    final data = Uint8List.fromList(utf8.encode(candidate));
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/storage',
      ByteData.sublistView(data),
    );
    return response != null &&
        response.lengthInBytes == 1 &&
        response.getUint8(0) == 0x31;
  }

  Iterable<String> get _candidates sync* {
    if (path != null) {
      yield path!;
      return;
    }
    yield 'ENVARC:VyseTV/recent-plays.json';
    yield 'PROGDIR:recent-plays.json';
    yield 'T:vysetv-recent-plays.json';
  }
}
