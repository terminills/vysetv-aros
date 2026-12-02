class ArosPlaylistSource {
  const ArosPlaylistSource({
    required this.name,
    required this.playlistAddress,
    this.guideAddress = '',
    this.kind = 'm3u',
    this.deviceAuth = '',
  });

  final String name;
  final String playlistAddress;
  final String guideAddress;
  final String kind;
  final String deviceAuth;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'playlistAddress': playlistAddress,
    'guideAddress': guideAddress,
    'kind': kind,
    'deviceAuth': deviceAuth,
  };

  factory ArosPlaylistSource.fromJson(Map<String, Object?> json) =>
      ArosPlaylistSource(
        name: json['name'] as String? ?? 'IPTV',
        playlistAddress: json['playlistAddress'] as String? ?? '',
        guideAddress: json['guideAddress'] as String? ?? '',
        kind: json['kind'] as String? ?? 'm3u',
        deviceAuth: json['deviceAuth'] as String? ?? '',
      );
}

class ArosHdhomerunDevice {
  const ArosHdhomerunDevice({
    required this.name,
    required this.model,
    required this.deviceId,
    required this.baseAddress,
    required this.lineupAddress,
    required this.deviceAuth,
    required this.tunerCount,
  });

  final String name;
  final String model;
  final String deviceId;
  final String baseAddress;
  final String lineupAddress;
  final String deviceAuth;
  final int tunerCount;

  ArosPlaylistSource asSource() => ArosPlaylistSource(
    name: '$name $deviceId',
    playlistAddress: lineupAddress,
    guideAddress: deviceAuth.isEmpty
        ? ''
        : 'https://api.hdhomerun.com/api/guide.php?DeviceAuth=$deviceAuth',
    kind: 'hdhomerun',
    deviceAuth: deviceAuth,
  );
}

class ArosChannel {
  const ArosChannel({
    required this.name,
    required this.streamAddress,
    this.id = '',
    this.logoAddress = '',
    this.group = 'Other',
    this.sourceName = '',
  });

  final String id;
  final String name;
  final String logoAddress;
  final String group;
  final String streamAddress;
  final String sourceName;

  ArosChannel fromSource(String value) => ArosChannel(
    id: id,
    name: name,
    logoAddress: logoAddress,
    group: group,
    streamAddress: streamAddress,
    sourceName: value,
  );
}

class ArosGuideProgramme {
  const ArosGuideProgramme({
    required this.channelId,
    required this.title,
    required this.start,
    required this.stop,
    this.description = '',
  });

  final String channelId;
  final String title;
  final DateTime start;
  final DateTime stop;
  final String description;

  bool isOnAt(DateTime instant) =>
      !instant.isBefore(start) && instant.isBefore(stop);
}

class ArosGuide {
  const ArosGuide({
    this.programmes = const <ArosGuideProgramme>[],
    this.channelNames = const <String, String>{},
  });

  final List<ArosGuideProgramme> programmes;
  final Map<String, String> channelNames;

  List<ArosGuideProgramme> scheduleFor(ArosChannel channel) {
    final wanted = channel.id.trim().toLowerCase();
    final channelName = channel.name.trim().toLowerCase();
    final matchingIds = <String>{
      if (wanted.isNotEmpty) wanted,
      for (final entry in channelNames.entries)
        if (entry.value.trim().toLowerCase() == channelName)
          entry.key.toLowerCase(),
    };
    return programmes
        .where((item) => matchingIds.contains(item.channelId.toLowerCase()))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
  }
}
