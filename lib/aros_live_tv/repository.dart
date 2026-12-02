import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'parsers.dart';

class ArosLiveTvSnapshot {
  const ArosLiveTvSnapshot({
    required this.source,
    required this.channels,
    required this.guide,
    this.warning = '',
  });

  final ArosPlaylistSource source;
  final List<ArosChannel> channels;
  final ArosGuide guide;
  final String warning;
}

class ArosLiveTvRepository {
  ArosLiveTvRepository({this.settingsPath});

  final String? settingsPath;

  Future<ArosPlaylistSource?> loadSavedSource() async {
    for (final path in _settingsCandidates) {
      final file = File(path);
      if (!await file.exists()) continue;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) continue;
      return ArosPlaylistSource.fromJson(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
    return null;
  }

  Future<void> saveSource(ArosPlaylistSource source) async {
    Object? lastError;
    for (final path in _writeSettingsCandidates) {
      try {
        if (!await _isWritable(path)) continue;
        final separator = path.lastIndexOf('/');
        if (separator > path.indexOf(':')) {
          await Directory(path.substring(0, separator)).create(recursive: true);
        }
        await File(path)
            .writeAsString(jsonEncode(source.toJson()), flush: true);
        return;
      } on Object catch (error) {
        lastError = error;
      }
    }
    throw FileSystemException('Could not save IPTV source', '$lastError');
  }

  Future<bool> _isWritable(String path) async {
    if (Platform.operatingSystem != 'aros') return true;
    final request = Uint8List.fromList(utf8.encode(path));
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/storage',
      ByteData.sublistView(request),
    );
    return response != null &&
        response.lengthInBytes == 1 &&
        response.getUint8(0) == 0x31;
  }

  Iterable<String> get _settingsCandidates sync* {
    if (settingsPath != null) {
      yield settingsPath!;
      return;
    }
    final override = Platform.environment['VYSETV_SETTINGS'];
    if (override != null && override.trim().isNotEmpty) {
      yield override.trim();
      return;
    }
    yield 'ENVARC:VyseTV/iptv-sources.json';
    yield 'PROGDIR:iptv-sources.json';
    yield 'T:vysetv-iptv-sources.json';
  }

  Iterable<String> get _writeSettingsCandidates sync* {
    if (settingsPath != null) {
      yield settingsPath!;
      return;
    }
    final override = Platform.environment['VYSETV_SETTINGS'];
    if (override != null && override.trim().isNotEmpty) {
      yield override.trim();
      return;
    }
    yield 'ENVARC:VyseTV/iptv-sources.json';
    yield 'PROGDIR:iptv-sources.json';
    yield 'T:vysetv-iptv-sources.json';
  }

  Future<ArosLiveTvSnapshot> load(ArosPlaylistSource source) async {
    final playlist = await _read(source.playlistAddress);
    final parsedChannels = source.kind == 'hdhomerun'
        ? _parseHdhomerunLineup(playlist)
        : const ArosM3uParser().parse(playlist);
    final channels = parsedChannels
        .map((channel) => channel.fromSource(source.name))
        .toList(growable: false);
    if (channels.isEmpty) {
      throw const FormatException(
        'The playlist contains no playable channels.',
      );
    }
    var guide = const ArosGuide();
    var warning = '';
    if (source.guideAddress.trim().isNotEmpty) {
      try {
        final guideText = await _read(source.guideAddress);
        guide = source.kind == 'hdhomerun'
            ? _parseHdhomerunGuide(guideText)
            : const ArosXmltvParser().parse(guideText);
      } on Object catch (error) {
        debugPrint('Live TV guide failed: $error');
        warning = 'The guide could not be loaded.';
      }
    }
    await saveSource(source);
    return ArosLiveTvSnapshot(
      source: source,
      channels: channels,
      guide: guide,
      warning: warning,
    );
  }

  Future<List<ArosHdhomerunDevice>> discoverHdhomerun({
    Duration wait = const Duration(milliseconds: 1100),
  }) async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    final addresses = <String>{};
    final done = Completer<void>();
    late StreamSubscription<RawSocketEvent> subscription;
    subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? datagram;
      while ((datagram = socket.receive()) != null) {
        if (_isHdhomerunReply(datagram!.data)) {
          addresses.add(datagram.address.address);
        }
      }
    });
    final request = hdhomerunDiscoveryRequest();
    socket.send(request, InternetAddress('255.255.255.255'), 65001);
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          final parts = address.address.split('.');
          if (parts.length != 4) continue;
          parts[3] = '255';
          socket.send(request, InternetAddress(parts.join('.')), 65001);
        }
      }
    } on Object {
      // AROS may expose UDP before interface enumeration. The global broadcast
      // above remains a valid discovery attempt in that configuration.
    }
    Timer(wait, () {
      subscription.cancel();
      socket.close();
      if (!done.isCompleted) done.complete();
    });
    await done.future;

    final devices = <ArosHdhomerunDevice>[];
    for (final address in addresses) {
      try {
        final raw = await _read('http://$address/discover.json');
        final json = jsonDecode(raw) as Map<String, Object?>;
        devices.add(
          ArosHdhomerunDevice(
            name: json['FriendlyName'] as String? ?? 'HDHomeRun',
            model: json['ModelNumber'] as String? ?? '',
            deviceId: json['DeviceID'] as String? ?? '',
            baseAddress: json['BaseURL'] as String? ?? 'http://$address',
            lineupAddress:
                json['LineupURL'] as String? ?? 'http://$address/lineup.json',
            deviceAuth: json['DeviceAuth'] as String? ?? '',
            tunerCount: (json['TunerCount'] as num?)?.toInt() ?? 0,
          ),
        );
      } on Object {
        // A device can disappear between its UDP reply and HTTP metadata.
      }
    }
    devices.sort((a, b) => a.deviceId.compareTo(b.deviceId));
    return devices;
  }

  Future<List<ArosHdhomerunDevice>> hydrateNativeHdhomerun(
    String nativeJson,
  ) async {
    final decoded = jsonDecode(nativeJson);
    if (decoded is! List) return const <ArosHdhomerunDevice>[];
    final devices = <ArosHdhomerunDevice>[];
    for (final raw in decoded.whereType<Map>()) {
      final record = raw.map((key, value) => MapEntry(key.toString(), value));
      final base = record['baseAddress']?.toString() ?? '';
      if (base.isEmpty) continue;
      try {
        final metadata = jsonDecode(await _read('$base/discover.json')) as Map;
        final json = metadata.map(
          (key, value) => MapEntry(key.toString(), value),
        );
        devices.add(
          ArosHdhomerunDevice(
            name: json['FriendlyName']?.toString() ?? 'HDHomeRun',
            model: json['ModelNumber']?.toString() ?? '',
            deviceId:
                json['DeviceID']?.toString() ??
                record['deviceId']?.toString() ??
                '',
            baseAddress: json['BaseURL']?.toString() ?? base,
            lineupAddress:
                json['LineupURL']?.toString() ??
                record['lineupAddress']?.toString() ??
                '$base/lineup.json',
            deviceAuth: json['DeviceAuth']?.toString() ?? '',
            tunerCount:
                (json['TunerCount'] as num?)?.toInt() ??
                (record['tunerCount'] as num?)?.toInt() ??
                0,
          ),
        );
      } on Object {
        devices.add(
          ArosHdhomerunDevice(
            name: 'HDHomeRun',
            model: '',
            deviceId: record['deviceId']?.toString() ?? '',
            baseAddress: base,
            lineupAddress:
                record['lineupAddress']?.toString() ?? '$base/lineup.json',
            deviceAuth: '',
            tunerCount: (record['tunerCount'] as num?)?.toInt() ?? 0,
          ),
        );
      }
    }
    return devices;
  }

  List<ArosChannel> _parseHdhomerunLineup(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! List) {
      throw const FormatException('Invalid HDHomeRun lineup.');
    }
    return decoded
        .whereType<Map>()
        .map((raw) {
          final json = raw.map((key, value) => MapEntry(key.toString(), value));
          final number = json['GuideNumber']?.toString() ?? '';
          final name = json['GuideName']?.toString() ?? 'Channel';
          final drm = json['DRM'] == 1 || json['DRM'] == true;
          final codec = json['VideoCodec']?.toString() ?? '';
          return ArosChannel(
            id: number,
            name: '$number  $name${drm ? '  (locked)' : ''}',
            streamAddress: json['URL']?.toString() ?? '',
            group: codec == 'HEVC' ? 'NextGen TV' : 'Antenna',
            logoAddress: '',
          );
        })
        .where((channel) => channel.streamAddress.isNotEmpty)
        .toList();
  }

  ArosGuide _parseHdhomerunGuide(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! List) return const ArosGuide();
    final names = <String, String>{};
    final programmes = <ArosGuideProgramme>[];
    for (final rawChannel in decoded.whereType<Map>()) {
      final channel = rawChannel.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final id = channel['GuideNumber']?.toString() ?? '';
      names[id] = channel['GuideName']?.toString() ?? id;
      final rawGuide = channel['Guide'];
      if (rawGuide is! List) continue;
      for (final rawProgramme in rawGuide.whereType<Map>()) {
        final programme = rawProgramme.map(
          (key, value) => MapEntry(key.toString(), value),
        );
        final start = (programme['StartTime'] as num?)?.toInt();
        final stop = (programme['EndTime'] as num?)?.toInt();
        final title = programme['Title']?.toString() ?? '';
        if (id.isEmpty || start == null || stop == null || title.isEmpty) {
          continue;
        }
        programmes.add(
          ArosGuideProgramme(
            channelId: id,
            title: title,
            start: DateTime.fromMillisecondsSinceEpoch(
              start * 1000,
              isUtc: true,
            ),
            stop: DateTime.fromMillisecondsSinceEpoch(stop * 1000, isUtc: true),
            description: programme['Synopsis']?.toString() ?? '',
          ),
        );
      }
    }
    return ArosGuide(programmes: programmes, channelNames: names);
  }

  Future<String> _read(String address) async {
    final trimmed = address.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final request = Uint8List.fromList(utf8.encode(trimmed));
      final response = await ServicesBinding.instance.defaultBinaryMessenger
          .send('vysetv/network', ByteData.sublistView(request));
      if (response == null || response.lengthInBytes < 3) {
        throw HttpException('The native AROS network service did not reply.');
      }
      final bytes = response.buffer.asUint8List(
        response.offsetInBytes,
        response.lengthInBytes,
      );
      final text = utf8.decode(bytes, allowMalformed: true);
      if (text.startsWith('ERR\n')) {
        throw HttpException(text.substring(4), uri: uri);
      }
      if (!text.startsWith('OK\n')) {
        throw HttpException('Invalid native AROS network response.', uri: uri);
      }
      return text.substring(3);
    }
    return File(trimmed).readAsString();
  }
}

Uint8List hdhomerunDiscoveryRequest() {
  final frame = <int>[0x00, 0x02, 0x00, 0x06, 0x01, 0x04, 0, 0, 0, 1];
  final crc = _crc32(frame);
  frame.addAll(<int>[
    crc & 0xff,
    (crc >> 8) & 0xff,
    (crc >> 16) & 0xff,
    (crc >> 24) & 0xff,
  ]);
  return Uint8List.fromList(frame);
}

bool _isHdhomerunReply(Uint8List frame) =>
    frame.length >= 8 && frame[0] == 0 && frame[1] == 3;

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    var x = (crc ^ byte) & 0xff;
    crc = (crc >> 8) & 0x00ffffff;
    for (var bit = 0; bit < 8; bit++) {
      x = (x & 1) != 0 ? ((x >> 1) ^ 0xedb88320) : (x >> 1);
    }
    crc ^= x;
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}
