// Native AROS entry point for the scoped VyseTV media-center port.
//
// This intentionally depends only on Flutter itself. The shared Plex,
// Jellyfin, Emby, IPTV and libmpv services are wired behind this shell as their
// AROS plugins become available; the scraper, torrent, debrid and party stacks
// from the upstream application are outside the AROS product scope.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'aros_live_tv/models.dart';
import 'aros_live_tv/repository.dart';
import 'aros_playback_history.dart';

void main(List<String> arguments) {
  final startPage = Platform.environment['VYSETV_START_PAGE'];
  final liveTv = startPage == 'LIVE_TV' || arguments.contains('--live-tv');
  final nativePlayer = arguments.contains('--native-player');
  final playerTitle = arguments
      .where((value) => value.startsWith('--player-title='))
      .map((value) => value.substring('--player-title='.length))
      .firstOrNull;
  runApp(
    VyseArosApp(
      initialPage: liveTv ? 'LIVE TV' : 'HOME',
      initialPlayer: nativePlayer,
      initialPlayerTitle: playerTitle,
    ),
  );
}

class VyseArosApp extends StatelessWidget {
  const VyseArosApp({
    super.key,
    this.initialPage = 'HOME',
    this.initialPlayer = false,
    this.initialPlayerTitle,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'VyseTV',
    theme: ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      fontFamily: 'Go Noto Current-Regular',
      scaffoldBackgroundColor: Colors.transparent,
      colorScheme: const ColorScheme.dark(
        primary: Color(0xffffa53a),
        secondary: Color(0xff7a5cff),
        surface: Color(0xff0e1020),
      ),
    ),
    home: _MediaHome(
      initialPage: initialPage,
      initialPlayer: initialPlayer,
      initialPlayerTitle: initialPlayerTitle,
    ),
  );
}

class _MediaHome extends StatefulWidget {
  const _MediaHome({
    required this.initialPage,
    required this.initialPlayer,
    this.initialPlayerTitle,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;

  @override
  State<_MediaHome> createState() => _MediaHomeState();
}

class _MediaHomeState extends State<_MediaHome> {
  final _history = ArosPlaybackHistory();
  List<ArosRecentPlay> _recent = const <ArosRecentPlay>[];
  late String _activity = widget.initialPlayer
      ? 'Playing ${widget.initialPlayerTitle ?? 'direct stream'}'
      : 'Good evening';
  late bool _playerActive = widget.initialPlayer;
  bool _fullscreen = false;
  late String _page = widget.initialPage;

  static const _amber = Color(0xffffa53a);
  static const _dim = Color(0xffa3a8c3);

  @override
  void initState() {
    super.initState();
    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      'vysetv/window-state',
      (data) async {
        if (data != null) {
          _applyWindowState(
            utf8.decode(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            ),
          );
        }
        return null;
      },
    );
    _loadRecent();
    _sendWindowCommand('query').then(_applyWindowState);
  }

  @override
  void dispose() {
    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      'vysetv/window-state',
      null,
    );
    super.dispose();
  }

  Future<void> _loadRecent() async {
    final recent = await _history.load();
    if (mounted) setState(() => _recent = recent);
  }

  void _playLive(ArosChannel channel, String sourceName) {
    setState(() {
      _activity = 'Playing ${channel.name}';
      _playerActive = true;
    });
    _sendPlayerCommand('play-uri:${channel.streamAddress}');
    _history
        .record(
          ArosRecentPlay(
            name: channel.name,
            streamAddress: channel.streamAddress,
            sourceName: sourceName,
            playedAt: DateTime.now().toUtc(),
          ),
        )
        .then((recent) {
          if (mounted) setState(() => _recent = recent);
        });
  }

  void _resume(ArosRecentPlay entry) {
    _playLive(
      ArosChannel(name: entry.name, streamAddress: entry.streamAddress),
      entry.sourceName,
    );
  }

  @override
  Widget build(BuildContext context) {
    final playerSurface = _NativePlayerSurface(
      activity: _activity,
      fullscreen: _fullscreen,
      onFullscreen: _toggleFullscreen,
      onBack: _leavePlayer,
    );
    return Scaffold(
      body: _playerActive && _fullscreen
          ? playerSurface
          : Row(
              children: [
                Container(
                  width: 116,
                  padding: const EdgeInsets.fromLTRB(14, 18, 10, 12),
                  decoration: const BoxDecoration(
                    color: Color(0xff090a13),
                    border: Border(right: BorderSide(color: Color(0x18ffffff))),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _Wordmark(),
                      const SizedBox(height: 22),
                      for (final page in const <String>[
                        'HOME',
                        'MOVIES',
                        'SHOWS',
                        'LIVE TV',
                        'MUSIC',
                        'LIBRARY',
                      ])
                        _NavItem(
                          page,
                          _page == page,
                          onTap: () => setState(() => _page = page),
                        ),
                      const Spacer(),
                      _NavItem(
                        'SETTINGS',
                        _page == 'SETTINGS',
                        onTap: () => setState(() => _page = 'SETTINGS'),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'AROS RC',
                        style: TextStyle(
                          fontSize: 8,
                          color: Color(0xff61668a),
                          letterSpacing: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _playerActive
                      ? playerSurface
                      : _page == 'LIVE TV'
                      ? _ArosLiveTvPage(onPlay: _playLive)
                      : _page == 'SETTINGS'
                      ? const _ArosSettingsPage()
                      : Stack(
                          children: [
                            Positioned.fill(
                              child: _Backdrop(playerActive: _playerActive),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                22,
                                17,
                                18,
                                14,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        _activity,
                                        style: const TextStyle(
                                          color: _dim,
                                          fontSize: 11,
                                        ),
                                      ),
                                      const Spacer(),
                                      _Pill('PLEX'),
                                      const SizedBox(width: 6),
                                      _Pill('JELLYFIN'),
                                      const SizedBox(width: 6),
                                      _Pill('HDHOMERUN'),
                                    ],
                                  ),
                                  const Spacer(),
                                  const Text(
                                    'YOUR MEDIA. ONE PLACE.',
                                    style: TextStyle(
                                      fontSize: 24,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: .5,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  const SizedBox(
                                    width: 350,
                                    child: Text(
                                      'Movies, series and live television from every server on your network.',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        height: 1.35,
                                        color: _dim,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 11),
                                  Row(
                                    children: [
                                      FilledButton(
                                        onPressed: () {
                                          setState(() {
                                            _activity =
                                                'Playing native libmpv preview';
                                            _playerActive = true;
                                          });
                                          final Uint8List command =
                                              Uint8List.fromList(
                                                utf8.encode('play-demo'),
                                              );
                                          ServicesBinding
                                              .instance
                                              .defaultBinaryMessenger
                                              .send(
                                                'vysetv/player',
                                                ByteData.sublistView(command),
                                              )
                                              ?.ignore();
                                          debugPrint(
                                            'VyseTV AROS: continue selected',
                                          );
                                        },
                                        style: FilledButton.styleFrom(
                                          backgroundColor: _amber,
                                          foregroundColor: const Color(
                                            0xff151006,
                                          ),
                                          minimumSize: const Size(90, 30),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 15,
                                          ),
                                        ),
                                        child: const Text(
                                          'CONTINUE',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: () {
                                          setState(() {
                                            _activity = 'Playing packaged A/V through AHI';
                                            _playerActive = true;
                                          });
                                          final Uint8List command =
                                              Uint8List.fromList(
                                                utf8.encode(
                                                  'play-uri:T:vyse-demo.mp4',
                                                ),
                                              );
                                          ServicesBinding
                                              .instance
                                              .defaultBinaryMessenger
                                              .send(
                                                'vysetv/player',
                                                ByteData.sublistView(command),
                                              )
                                              ?.ignore();
                                          debugPrint(
                                            'VyseTV AROS: packaged A/V selected',
                                          );
                                        },
                                        style: OutlinedButton.styleFrom(
                                          minimumSize: const Size(82, 30),
                                          side: const BorderSide(
                                            color: Color(0x44ffffff),
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 13,
                                          ),
                                        ),
                                        child: const Text(
                                          'A/V TEST',
                                          style: TextStyle(fontSize: 10),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  _SectionTitle(
                                    'RECENTLY PLAYED',
                                    _recent.isEmpty
                                        ? ''
                                        : '${_recent.length} SAVED',
                                  ),
                                  const SizedBox(height: 7),
                                  if (_recent.isEmpty)
                                    const _EmptyRecent()
                                  else
                                    Row(
                                      children: [
                                        for (
                                          var index = 0;
                                          index < _recent.take(3).length;
                                          ++index
                                        ) ...[
                                          if (index > 0)
                                            const SizedBox(width: 8),
                                          Expanded(
                                            child: _RecentCard(
                                              _recent[index],
                                              onTap: () =>
                                                  _resume(_recent[index]),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  void _leavePlayer() {
    if (_fullscreen) {
      _sendWindowCommand('windowed').then(_applyWindowState);
    }
    _sendPlayerCommand('stop');
    setState(() {
      _fullscreen = false;
      _playerActive = false;
      _page = 'LIVE TV';
    });
  }

  void _toggleFullscreen() {
    _sendWindowCommand('toggle').then(_applyWindowState);
  }

  void _applyWindowState(String response) {
    if (!mounted) return;
    final fullscreen = response.contains('fullscreen=1');
    if (fullscreen != _fullscreen) {
      setState(() => _fullscreen = fullscreen);
    }
  }

  Future<String> _sendWindowCommand(String value) async {
    final command = Uint8List.fromList(utf8.encode(value));
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/window',
      ByteData.sublistView(command),
    );
    if (response == null) return '';
    return utf8.decode(
      response.buffer.asUint8List(
        response.offsetInBytes,
        response.lengthInBytes,
      ),
    );
  }

  void _sendPlayerCommand(String value) {
    final command = Uint8List.fromList(utf8.encode(value));
    ServicesBinding.instance.defaultBinaryMessenger
        .send('vysetv/player', ByteData.sublistView(command))
        ?.ignore();
  }
}

class _ArosSettingsPage extends StatefulWidget {
  const _ArosSettingsPage();

  @override
  State<_ArosSettingsPage> createState() => _ArosSettingsPageState();
}

class _ArosSettingsPageState extends State<_ArosSettingsPage> {
  String _selected = 'automatic';
  String _active = 'Detecting…';
  String _renderer = '';
  String _notice = '';
  String _decodeMode = 'automatic';
  String _decodeThreads = '0';
  String _activeDecoder = 'Detecting…';
  String _decodeNotice = '';

  @override
  void initState() {
    super.initState();
    _request('get');
    _decodeRequest('get');
  }

  Future<void> _decodeRequest(String command) async {
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/decoding',
      ByteData.sublistView(Uint8List.fromList(utf8.encode(command))),
    );
    if (!mounted || response == null) return;
    final values = <String, String>{};
    final bytes = response.buffer.asUint8List(
      response.offsetInBytes,
      response.lengthInBytes,
    );
    for (final line in utf8.decode(bytes).split('\n')) {
      final separator = line.indexOf('=');
      if (separator > 0) {
        values[line.substring(0, separator)] = line.substring(separator + 1);
      }
    }
    setState(() {
      _decodeMode = values['mode'] ?? _decodeMode;
      _decodeThreads = values['threads'] ?? _decodeThreads;
      _activeDecoder = values['active'] ?? _activeDecoder;
      if (command.startsWith('set-')) {
        _decodeNotice = values['saved'] == '1'
            ? 'Saved. The next video will use this setting.'
            : 'This media is read-only; the setting was not saved.';
      }
    });
  }

  Future<void> _request(String command) async {
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/graphics',
      ByteData.sublistView(Uint8List.fromList(utf8.encode(command))),
    );
    if (!mounted || response == null) return;
    final values = <String, String>{};
    final bytes = response.buffer.asUint8List(
      response.offsetInBytes,
      response.lengthInBytes,
    );
    for (final line in utf8.decode(bytes).split('\n')) {
      final separator = line.indexOf('=');
      if (separator > 0) {
        values[line.substring(0, separator)] = line.substring(separator + 1);
      }
    }
    setState(() {
      _selected = values['selected'] ?? _selected;
      _active = values['active'] ?? _active;
      _renderer = values['renderer'] ?? _renderer;
      if (command.startsWith('set:')) {
        _notice = values['saved'] == '1'
            ? 'Saved. Restart VyseTV to change the renderer.'
            : 'This media is read-only; the setting was not saved.';
      }
    });
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xff0b0d18),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'GRAPHICS',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: .8,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              'Active: $_active${_renderer.isEmpty ? '' : ' · $_renderer'}',
              style: const TextStyle(fontSize: 10, color: Color(0xffa3a8c3)),
            ),
            const SizedBox(height: 15),
            _GraphicsChoice(
              title: 'Automatic',
              detail: 'Use the accelerated Mesa driver when available.',
              selected: _selected == 'automatic',
              onTap: () => _request('set:automatic'),
            ),
            _GraphicsChoice(
              title: 'OpenGL',
              detail: 'Force Flutter GPU composition through EGL and Mesa.',
              selected: _selected == 'opengl',
              onTap: () => _request('set:opengl'),
            ),
            _GraphicsChoice(
              title: 'Software',
              detail: 'Compatibility fallback for systems without working 3D.',
              selected: _selected == 'software',
              onTap: () => _request('set:software'),
            ),
            if (_notice.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                _notice,
                style: const TextStyle(fontSize: 10, color: Color(0xffffba69)),
              ),
            ],
            const SizedBox(height: 18),
            const Text(
              'VIDEO DECODING',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: .8,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              'Active: $_activeDecoder · CPU threads: ${_decodeThreads == '0' ? 'Automatic' : _decodeThreads}',
              style: const TextStyle(fontSize: 10, color: Color(0xffa3a8c3)),
            ),
            const SizedBox(height: 15),
            _GraphicsChoice(
              title: 'Automatic',
              detail: 'Use hardware decoding when supported, otherwise use all available CPU cores.',
              selected: _decodeMode == 'automatic',
              onTap: () => _decodeRequest('set-mode:automatic'),
            ),
            _GraphicsChoice(
              title: 'Hardware preferred',
              detail: 'Prefer the VA-API / gfx.hidd decoder and copy decoded frames to the renderer.',
              selected: _decodeMode == 'hardware',
              onTap: () => _decodeRequest('set-mode:hardware'),
            ),
            _GraphicsChoice(
              title: 'Software',
              detail: 'Disable hardware decode and use the CPU decoder.',
              selected: _decodeMode == 'software',
              onTap: () => _decodeRequest('set-mode:software'),
            ),
            const SizedBox(height: 7),
            const Text(
              'CPU THREADS',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            _GraphicsChoice(
              title: 'Automatic',
              detail: 'Let FFmpeg use the cores available on this machine.',
              selected: _decodeThreads == '0',
              onTap: () => _decodeRequest('set-threads:0'),
            ),
            _GraphicsChoice(
              title: 'Single core (diagnostic)',
              detail: 'Reproduce or isolate decoder SMP problems; slower for HD video.',
              selected: _decodeThreads == '1',
              onTap: () => _decodeRequest('set-threads:1'),
            ),
            if (_decodeNotice.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                _decodeNotice,
                style: const TextStyle(fontSize: 10, color: Color(0xffffba69)),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _GraphicsChoice extends StatelessWidget {
  const _GraphicsChoice({
    required this.title,
    required this.detail,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: selected ? const Color(0xff151827) : const Color(0xff121526),
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 16,
                color: selected
                    ? const Color(0xffffa53a)
                    : const Color(0xff737895),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: const TextStyle(
                        fontSize: 9,
                        color: Color(0xffa3a8c3),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _NativePlayerSurface extends StatelessWidget {
  const _NativePlayerSurface({
    required this.activity,
    required this.fullscreen,
    required this.onFullscreen,
    required this.onBack,
  });

  final String activity;
  final bool fullscreen;
  final VoidCallback onFullscreen;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onDoubleTap: onFullscreen,
    child: Stack(
      children: [
        const Positioned.fill(
          child: ColoredBox(
            color: Colors.black,
            child: Texture(textureId: 1, freeze: false),
          ),
        ),
        Positioned(
          left: 12,
          top: 10,
          right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0x88000000),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                const Icon(Icons.live_tv, size: 14, color: Color(0xffffa53a)),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    activity,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10),
                  ),
                ),
                TextButton(
                  onPressed: onFullscreen,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                  ),
                  child: Text(fullscreen ? 'WINDOWED' : 'FULLSCREEN'),
                ),
                TextButton.icon(
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back, size: 13),
                  label: const Text('BACK TO GUIDE'),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _ArosLiveTvPage extends StatefulWidget {
  const _ArosLiveTvPage({required this.onPlay});

  final void Function(ArosChannel channel, String sourceName) onPlay;

  @override
  State<_ArosLiveTvPage> createState() => _ArosLiveTvPageState();
}

class _ArosLiveTvPageState extends State<_ArosLiveTvPage> {
  static const _bundledPublicSource = ArosPlaylistSource(
    name: 'IPTV-org public channels',
    playlistAddress: 'PROGDIR:iptv-org-index.m3u',
  );

  final _repository = ArosLiveTvRepository();
  ArosLiveTvSnapshot? _snapshot;
  ArosChannel? _selected;
  String _group = 'All';
  String _status = 'Add an M3U playlist to begin.';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    // Let the first AROS frame reach Intuition before any filesystem or
    // network work begins.  Some native socket paths can take long enough to
    // make an otherwise healthy page look like a blank render failure.
    WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
  }

  Future<void> _restore() async {
    try {
      final source =
          await _repository.loadSavedSource() ?? _bundledPublicSource;
      debugPrint(
        'VyseTV Live TV restore: ${source.name} '
        'guide=${source.guideAddress.trim().isNotEmpty}',
      );
      if (source.playlistAddress.isNotEmpty) {
        await _load(source);
      }
    } catch (error) {
      debugPrint('VyseTV Live TV restore failed: $error');
      if (mounted) setState(() => _status = 'Saved source: $error');
    }
  }

  Future<void> _load(ArosPlaylistSource source) async {
    setState(() {
      _loading = true;
      _status = 'Loading ${source.name}…';
    });
    try {
      final snapshot = await _repository.load(source);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _selected = snapshot.channels.first;
        _group = 'All';
        _status = snapshot.warning.isEmpty
            ? '${snapshot.channels.length} channels from ${snapshot.source.name}'
            : '${snapshot.channels.length} channels • ${snapshot.warning}';
      });
    } catch (error) {
      debugPrint('VyseTV Live TV load failed: $error');
      if (mounted) setState(() => _status = 'Could not load playlist: $error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showSourceDialog() async {
    final current = _snapshot?.source;
    final name = TextEditingController(text: current?.name ?? 'My IPTV');
    final playlist = TextEditingController(
      text: current?.playlistAddress ?? '',
    );
    final guide = TextEditingController(text: current?.guideAddress ?? '');
    final source = await showDialog<ArosPlaylistSource>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xff111424),
        title: const Text('IPTV source', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 390,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SourceField(controller: name, label: 'Name'),
              const SizedBox(height: 8),
              _SourceField(
                controller: playlist,
                label: 'M3U playlist URL or AROS path',
              ),
              const SizedBox(height: 8),
              _SourceField(
                controller: guide,
                label: 'XMLTV guide URL or path (optional)',
              ),
              const SizedBox(height: 8),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Examples: http://server/channels.m3u  •  Work:TV/channels.m3u',
                  style: TextStyle(fontSize: 8, color: Color(0xff9298b5)),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () {
              if (playlist.text.trim().isEmpty) return;
              Navigator.pop(
                context,
                ArosPlaylistSource(
                  name: name.text.trim().isEmpty ? 'IPTV' : name.text.trim(),
                  playlistAddress: playlist.text.trim(),
                  guideAddress: guide.text.trim(),
                ),
              );
            },
            child: const Text('LOAD'),
          ),
        ],
      ),
    );
    name.dispose();
    playlist.dispose();
    guide.dispose();
    if (source != null && mounted) await _load(source);
  }

  Future<void> _findHdhomerun() async {
    setState(() {
      _loading = true;
      _status = 'Looking for HDHomeRun tuners…';
    });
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
        devices = await _repository.hydrateNativeHdhomerun(json);
      }
      if (devices.isEmpty && Platform.operatingSystem != 'aros') {
        devices = await _repository.discoverHdhomerun();
      }
      if (!mounted) return;
      if (devices.isEmpty) {
        setState(
          () => _status = 'No HDHomeRun tuner answered on this network.',
        );
        return;
      }
      ArosHdhomerunDevice selected = devices.first;
      if (devices.length > 1) {
        final choice = await showDialog<ArosHdhomerunDevice>(
          context: context,
          builder: (context) => SimpleDialog(
            backgroundColor: const Color(0xff111424),
            title: const Text('Choose HDHomeRun'),
            children: [
              for (final device in devices)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, device),
                  child: Text(
                    '${device.name} ${device.deviceId}  •  ${device.tunerCount} tuners',
                  ),
                ),
            ],
          ),
        );
        if (choice == null) return;
        selected = choice;
      }
      await _load(selected.asSource());
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'HDHomeRun discovery failed: $error');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final groups = <String>['All'];
    if (snapshot != null) {
      groups.addAll(
        snapshot.channels.map((item) => item.group).toSet()..remove(''),
      );
    }
    final visible = snapshot == null
        ? const <ArosChannel>[]
        : snapshot.channels
              .where((item) => _group == 'All' || item.group == _group)
              .toList();
    final schedule = snapshot == null || _selected == null
        ? const <ArosGuideProgramme>[]
        : snapshot.guide.scheduleFor(_selected!);
    final now = DateTime.now().toUtc();
    final current = schedule.cast<ArosGuideProgramme?>().firstWhere(
      (item) => item!.isOnAt(now),
      orElse: () => null,
    );
    final next = current == null
        ? schedule.cast<ArosGuideProgramme?>().firstWhere(
            (item) => item!.start.isAfter(now),
            orElse: () => null,
          )
        : schedule.cast<ArosGuideProgramme?>().firstWhere(
            (item) =>
                item!.start.isAtSameMomentAs(current.stop) ||
                item.start.isAfter(current.stop),
            orElse: () => null,
          );

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xff263044), Color(0xff111526), Color(0xff07080f)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 15, 16, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  'LIVE TV',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
                const SizedBox(width: 10),
                if (_loading)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _findHdhomerun,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.sensors, size: 13),
                  label: const Text('TUNER'),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _showSourceDialog,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.playlist_add, size: 13),
                  label: Text(
                    snapshot == null ? 'ADD PLAYLIST' : 'EDIT SOURCE',
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Refresh playlist and guide',
                  onPressed: _loading || snapshot == null
                      ? null
                      : () => _load(snapshot.source),
                  icon: const Icon(Icons.refresh, size: 18),
                ),
              ],
            ),
            Text(
              _status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 9, color: Color(0xffa3a8c3)),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 112,
                    child: _GroupList(
                      groups: groups,
                      selected: _group,
                      onSelected: (value) => setState(() {
                        _group = value;
                        final matches = snapshot?.channels.where(
                          (item) => value == 'All' || item.group == value,
                        );
                        if (matches != null && matches.isNotEmpty) {
                          _selected = matches.first;
                        }
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: _ChannelList(
                      channels: visible,
                      selected: _selected,
                      onSelected: (value) => setState(() => _selected = value),
                      onPlay: (channel) => widget.onPlay(
                        channel,
                        snapshot?.source.name ?? 'Live TV',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 4,
                    child: _GuidePanel(
                      channel: _selected,
                      current: current,
                      next: next,
                      onPlay: _selected == null
                          ? null
                          : () => widget.onPlay(
                              _selected!,
                              snapshot?.source.name ?? 'Live TV',
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceField extends StatelessWidget {
  const _SourceField({required this.controller, required this.label});
  final TextEditingController controller;
  final String label;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    style: const TextStyle(fontSize: 10),
    decoration: InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(fontSize: 9),
      isDense: true,
      border: const OutlineInputBorder(),
    ),
  );
}

class _GroupList extends StatelessWidget {
  const _GroupList({
    required this.groups,
    required this.selected,
    required this.onSelected,
  });
  final List<String> groups;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => Container(
    decoration: _panelDecoration,
    child: ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 5),
      itemCount: groups.length,
      itemBuilder: (context, index) {
        final group = groups[index];
        return InkWell(
          onTap: () => onSelected(group),
          child: Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.centerLeft,
            color: selected == group ? const Color(0x24ffa53a) : null,
            child: Text(
              group.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w700,
                color: selected == group
                    ? const Color(0xffffb65d)
                    : const Color(0xffa3a8c3),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _ChannelList extends StatelessWidget {
  const _ChannelList({
    required this.channels,
    required this.selected,
    required this.onSelected,
    required this.onPlay,
  });
  final List<ArosChannel> channels;
  final ArosChannel? selected;
  final ValueChanged<ArosChannel> onSelected;
  final ValueChanged<ArosChannel> onPlay;

  @override
  Widget build(BuildContext context) => Container(
    decoration: _panelDecoration,
    child: channels.isEmpty
        ? const Center(
            child: Text(
              'No channels',
              style: TextStyle(fontSize: 9, color: Color(0xff8d92ad)),
            ),
          )
        : ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: channels.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final channel = channels[index];
              return InkWell(
                onTap: () => onSelected(channel),
                onDoubleTap: () => onPlay(channel),
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  color: identical(channel, selected)
                      ? const Color(0x20ffffff)
                      : null,
                  child: Row(
                    children: [
                      const Icon(
                        Icons.live_tv,
                        size: 13,
                        color: Color(0xffffa53a),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          channel.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 9),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
  );
}

class _GuidePanel extends StatelessWidget {
  const _GuidePanel({
    required this.channel,
    required this.current,
    required this.next,
    required this.onPlay,
  });
  final ArosChannel? channel;
  final ArosGuideProgramme? current;
  final ArosGuideProgramme? next;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: _panelDecoration,
    child: channel == null
        ? const Center(child: Text('Select a channel'))
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                channel!.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                channel!.group,
                style: const TextStyle(fontSize: 8, color: Color(0xffa3a8c3)),
              ),
              const SizedBox(height: 12),
              _ProgrammeLine(label: 'NOW', programme: current),
              const SizedBox(height: 10),
              _ProgrammeLine(label: 'NEXT', programme: next),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: onPlay,
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: const Text('WATCH LIVE'),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Double-click a channel to play immediately.',
                style: TextStyle(fontSize: 7.5, color: Color(0xff777d9b)),
              ),
            ],
          ),
  );
}

class _ProgrammeLine extends StatelessWidget {
  const _ProgrammeLine({required this.label, required this.programme});
  final String label;
  final ArosGuideProgramme? programme;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(
          fontSize: 7,
          letterSpacing: 1,
          color: Color(0xffffa53a),
        ),
      ),
      const SizedBox(height: 2),
      Text(
        programme == null ? 'Guide information unavailable' : programme!.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
      ),
      if (programme != null)
        Text(
          '${_clock(programme!.start)}–${_clock(programme!.stop)}',
          style: const TextStyle(fontSize: 7.5, color: Color(0xffa3a8c3)),
        ),
    ],
  );

  static String _clock(DateTime value) {
    final local = value.toLocal();
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    return '$hour:$minute ${local.hour < 12 ? 'AM' : 'PM'}';
  }
}

const _panelDecoration = BoxDecoration(
  color: Color(0xb30b0d17),
  border: Border.fromBorderSide(BorderSide(color: Color(0x22ffffff))),
  borderRadius: BorderRadius.all(Radius.circular(7)),
);

class _Wordmark extends StatelessWidget {
  const _Wordmark();
  @override
  Widget build(BuildContext context) => const Row(
    children: [
      CustomPaint(size: Size(20, 20), painter: _HelmPainter()),
      SizedBox(width: 6),
      Text(
        'VYSE\nTV',
        style: TextStyle(
          fontSize: 11,
          height: .85,
          fontWeight: FontWeight.w900,
          letterSpacing: 1.5,
        ),
      ),
    ],
  );
}

class _HelmPainter extends CustomPainter {
  const _HelmPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final glow = Paint()..color = const Color(0x44ff8a1a);
    canvas.drawCircle(size.center(Offset.zero), 9, glow);
    final p = Paint()..color = const Color(0xffff8a1a);
    canvas.drawPath(
      Path()
        ..moveTo(1, 7)
        ..lineTo(9, 9)
        ..lineTo(8, 12)
        ..close(),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(19, 7)
        ..lineTo(11, 9)
        ..lineTo(12, 12)
        ..close(),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _NavItem extends StatelessWidget {
  const _NavItem(this.label, this.selected, {this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(5),
    child: Container(
      height: 29,
      margin: const EdgeInsets.only(bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: selected ? const Color(0x20ffa53a) : Colors.transparent,
        border: Border(
          left: BorderSide(
            color: selected ? const Color(0xffffa53a) : Colors.transparent,
            width: 2,
          ),
        ),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          letterSpacing: .8,
          fontWeight: FontWeight.w700,
          color: selected ? const Color(0xffffc06f) : const Color(0xff8d92ad),
        ),
      ),
    ),
  );
}

class _Pill extends StatelessWidget {
  const _Pill(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: const Color(0x220e1020),
      border: Border.all(color: const Color(0x22ffffff)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      children: [
        Container(
          width: 4,
          height: 4,
          decoration: const BoxDecoration(
            color: Color(0xff5be19c),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 7.5,
            color: Color(0xffb8bdd3),
            letterSpacing: .5,
          ),
        ),
      ],
    ),
  );
}

class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.playerActive});

  final bool playerActive;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: playerActive
            ? const [Color(0x6630243e), Color(0x99111526), Color(0xcc07080f)]
            : const [Color(0xff30243e), Color(0xff111526), Color(0xff07080f)],
        stops: [0, .48, 1],
      ),
    ),
    child: CustomPaint(painter: _StarsPainter()),
  );
}

class _StarsPainter extends CustomPainter {
  const _StarsPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(0x18ffffff);
    for (var i = 0; i < 36; i++) {
      final x = ((i * 83) % 509) / 509 * size.width;
      final y = ((i * 47) % 233) / 233 * size.height * .7;
      canvas.drawCircle(Offset(x, y), i % 5 == 0 ? 1.1 : .55, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, this.action);
  final String title;
  final String action;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: .8,
        ),
      ),
      const Spacer(),
      Text(
        action,
        style: const TextStyle(
          fontSize: 8,
          color: Color(0xffffa53a),
          letterSpacing: .5,
        ),
      ),
    ],
  );
}

class _EmptyRecent extends StatelessWidget {
  const _EmptyRecent();

  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    alignment: Alignment.centerLeft,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: BoxDecoration(
      color: const Color(0x33090a13),
      border: Border.all(color: const Color(0x20ffffff)),
      borderRadius: BorderRadius.circular(7),
    ),
    child: const Text(
      'Nothing played yet. Choose a Live TV channel to start your history.',
      style: TextStyle(fontSize: 8.5, color: Color(0xffa3a8c3)),
    ),
  );
}

class _RecentCard extends StatelessWidget {
  const _RecentCard(this.entry, {required this.onTap});

  final ArosRecentPlay entry;
  final VoidCallback onTap;

  String get _when {
    final elapsed = DateTime.now().toUtc().difference(entry.playedAt);
    if (elapsed.inMinutes < 1) return 'just now';
    if (elapsed.inHours < 1) return '${elapsed.inMinutes} min ago';
    if (elapsed.inDays < 1) return '${elapsed.inHours} hr ago';
    return '${elapsed.inDays} day${elapsed.inDays == 1 ? '' : 's'} ago';
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(7),
    child: Container(
      height: 72,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xff263e57), Color(0xff10131d)],
        ),
        border: Border.all(color: const Color(0x20ffffff)),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.play_circle_outline, size: 13),
              const Spacer(),
              Text(
                _when,
                style: const TextStyle(fontSize: 7, color: Color(0xff9da5c1)),
              ),
            ],
          ),
          const Spacer(),
          Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w800,
              letterSpacing: .35,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            entry.sourceName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 7.5, color: Color(0xffc0c4d6)),
          ),
        ],
      ),
    ),
  );
}
