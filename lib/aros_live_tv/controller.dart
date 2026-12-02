import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'repository.dart';

/// The channel lineup shared by Home, Live TV and Guide.
class ArosLiveTvController extends ChangeNotifier {
  ArosLiveTvController({
    ArosLiveTvRepository? repository,
    ArosLiveTvSnapshot? initialSnapshot,
  }) : repository = repository ?? ArosLiveTvRepository(),
       _snapshot = initialSnapshot,
       _status = initialSnapshot == null
           ? 'Add channels to begin.'
           : _countText(initialSnapshot.channels.length);

  static const bundledChannels = ArosPlaylistSource(
    name: 'Internet channels',
    playlistAddress: 'PROGDIR:iptv-org-index.m3u',
  );

  final ArosLiveTvRepository repository;
  ArosLiveTvSnapshot? _snapshot;
  String _status;
  bool _loading = false;
  bool _disposed = false;
  bool _savedTried = false;
  bool _bundledTried = false;
  Future<void>? _restoring;

  ArosLiveTvSnapshot? get snapshot => _snapshot;
  String get status => _status;
  bool get loading => _loading;

  static String _countText(int count) =>
      count == 1 ? '1 channel' : '$count channels';

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void report(String status) {
    _status = status;
    _changed();
  }

  /// Loads the lineup the viewer last used. With [savedOnly] false the
  /// channels that ship with the player are used when nothing was saved.
  Future<void> restore({bool savedOnly = false}) async {
    await _restoring;
    if (_snapshot != null || _loading) return;
    if (savedOnly ? _savedTried : _bundledTried) return;
    _savedTried = true;
    if (!savedOnly) _bundledTried = true;
    final work = _restore(savedOnly);
    _restoring = work;
    try {
      await work;
    } finally {
      if (identical(_restoring, work)) _restoring = null;
    }
  }

  Future<void> _restore(bool savedOnly) async {
    try {
      final source =
          await repository.loadSavedSource() ??
          (savedOnly ? null : bundledChannels);
      if (source == null || source.playlistAddress.isEmpty) return;
      debugPrint(
        'Live TV restore: ${source.name} '
        'guide=${source.guideAddress.trim().isNotEmpty}',
      );
      await load(source);
    } on Object catch (error) {
      debugPrint('Live TV restore failed: $error');
      report('Your saved channels could not be loaded.');
    }
  }

  Future<bool> load(ArosPlaylistSource source) async {
    _loading = true;
    _status = 'Loading ${source.name}…';
    _changed();
    try {
      final snapshot = await repository.load(source);
      _snapshot = snapshot;
      final count = _countText(snapshot.channels.length);
      _status = snapshot.warning.isEmpty
          ? count
          : '$count · ${snapshot.warning}';
      return true;
    } on Object catch (error) {
      debugPrint('Live TV load failed: $error');
      _status = 'These channels could not be loaded. Check the address and try again.';
      return false;
    } finally {
      _loading = false;
      _changed();
    }
  }

  /// Looks for antenna tuners on the home network.
  Future<List<ArosHdhomerunDevice>> findTuners() async {
    _loading = true;
    _status = 'Looking for your antenna tuner…';
    _changed();
    try {
      final request = Uint8List.fromList(utf8.encode('discover'));
      final response = await ServicesBinding.instance.defaultBinaryMessenger
          .send('vysetv/hdhomerun', ByteData.sublistView(request));
      var devices = <ArosHdhomerunDevice>[];
      if (response != null && response.lengthInBytes > 0) {
        final json = utf8.decode(
          response.buffer.asUint8List(
            response.offsetInBytes,
            response.lengthInBytes,
          ),
        );
        devices = await repository.hydrateNativeHdhomerun(json);
      }
      if (devices.isEmpty && Platform.operatingSystem != 'aros') {
        devices = await repository.discoverHdhomerun();
      }
      if (devices.isEmpty) {
        _status = 'No antenna tuner was found on your home network.';
      }
      return devices;
    } on Object catch (error) {
      debugPrint('Antenna tuner search failed: $error');
      _status = 'Could not look for an antenna tuner. Try again.';
      return const <ArosHdhomerunDevice>[];
    } finally {
      _loading = false;
      _changed();
    }
  }

  /// The programme on [channel] at [instant], when the guide knows it.
  ArosGuideProgramme? onNow(ArosChannel channel, DateTime instant) {
    final utc = instant.toUtc();
    for (final item in _snapshot?.guide.scheduleFor(channel) ?? const []) {
      if (item.isOnAt(utc)) return item;
    }
    return null;
  }
}
