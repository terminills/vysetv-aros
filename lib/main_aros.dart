// Native AROS entry point for the scoped VyseTV media-center port.
//
// This intentionally depends only on Flutter itself. The shared Plex,
// Jellyfin, Emby, IPTV and libmpv services are wired behind this shell as their
// AROS plugins become available; the scraper, torrent, debrid and party stacks
// from the upstream application are outside the AROS product scope.
import 'dart:async';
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
    this.previewLiveSnapshot,
    this.previewNow,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;
  final ArosLiveTvSnapshot? previewLiveSnapshot;
  final DateTime? previewNow;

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
      previewLiveSnapshot: previewLiveSnapshot,
      previewNow: previewNow,
    ),
  );
}

class _MediaHome extends StatefulWidget {
  const _MediaHome({
    required this.initialPage,
    required this.initialPlayer,
    this.initialPlayerTitle,
    this.previewLiveSnapshot,
    this.previewNow,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;
  final ArosLiveTvSnapshot? previewLiveSnapshot;
  final DateTime? previewNow;

  @override
  State<_MediaHome> createState() => _MediaHomeState();
}

class _MediaHomeState extends State<_MediaHome> {
  static String _greeting(DateTime now) => now.hour < 5
      ? 'Good evening'
      : now.hour < 12
      ? 'Good morning'
      : now.hour < 18
      ? 'Good afternoon'
      : 'Good evening';

  final _history = ArosPlaybackHistory();
  final _liveRepository = ArosLiveTvRepository();
  List<ArosRecentPlay> _recent = const <ArosRecentPlay>[];
  String _liveSourceName = 'Live TV';
  late String _activity = widget.initialPlayer
      ? 'Playing ${widget.initialPlayerTitle ?? 'direct stream'}'
      : _greeting(DateTime.now());
  late bool _playerActive = widget.initialPlayer;
  String _playingSource = '';
  ArosGuideProgramme? _playingProgramme;
  bool _fullscreen = false;
  late String _page = widget.initialPage;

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
    _loadHomeData();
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

  Future<void> _loadHomeData() async {
    final recent = await _history.load();
    ArosPlaylistSource? source;
    try {
      source = await _liveRepository.loadSavedSource();
    } on Object {
      // A read-only or absent settings volume is a normal first-run state.
    }
    if (mounted) {
      setState(() {
        _recent = recent;
        _liveSourceName = source?.name ?? 'Live TV';
      });
    }
  }

  void _playLive(
    ArosChannel channel,
    String sourceName,
    ArosGuideProgramme? programme,
  ) {
    setState(() {
      _activity = channel.name;
      _playingSource = sourceName;
      _playingProgramme = programme;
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
      null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final playerSurface = _NativePlayerSurface(
      activity: _activity,
      sourceName: _playingSource,
      programme: _playingProgramme,
      now: widget.previewNow,
      fullscreen: _fullscreen,
      onFullscreen: _toggleFullscreen,
      onBack: _leavePlayer,
    );
    return Scaffold(
      body: _playerActive && _fullscreen
          ? playerSurface
          : Row(
              children: [
                _TenFootNavigation(
                  page: _page,
                  onSelected: (page) => setState(() => _page = page),
                ),
                Expanded(
                  child: _playerActive
                      ? playerSurface
                      : _page == 'LIVE TV'
                      ? _ArosLiveTvPage(
                          onPlay: _playLive,
                          initialSnapshot: widget.previewLiveSnapshot,
                          previewNow: widget.previewNow,
                        )
                      : _page == 'SETTINGS'
                      ? const _ArosSettingsPage()
                      : _TenFootHome(
                          activity: _activity,
                          sourceName: _liveSourceName,
                          recent: _recent,
                          onOpenLive: () => setState(() => _page = 'LIVE TV'),
                          onResume: _resume,
                          onPlayDemo: () {
                            setState(() {
                              _activity = 'Playing packaged A/V through AHI';
                              _playerActive = true;
                            });
                            _sendPlayerCommand('play-uri:T:vyse-demo.mp4');
                          },
                          now: widget.previewNow,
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

class _TenFootNavigation extends StatelessWidget {
  const _TenFootNavigation({required this.page, required this.onSelected});

  final String page;
  final ValueChanged<String> onSelected;

  static const _items = <(String, IconData)>[
    ('HOME', Icons.home_rounded),
    ('MOVIES', Icons.movie_rounded),
    ('SHOWS', Icons.tv_rounded),
    ('LIVE TV', Icons.live_tv_rounded),
    ('MUSIC', Icons.music_note_rounded),
    ('LIBRARY', Icons.video_library_rounded),
  ];

  @override
  Widget build(BuildContext context) => Container(
    width: 90,
    padding: const EdgeInsets.fromLTRB(12, 15, 10, 11),
    decoration: const BoxDecoration(
      color: Color(0xf5090a12),
      border: Border(right: BorderSide(color: Color(0x18ffffff))),
    ),
    child: Column(
      children: [
        const _Wordmark(),
        const SizedBox(height: 19),
        for (final item in _items)
          _TenFootNavItem(
            label: item.$1,
            icon: item.$2,
            selected: page == item.$1,
            onTap: () => onSelected(item.$1),
          ),
        const Spacer(),
        _TenFootNavItem(
          label: 'SETTINGS',
          icon: Icons.settings_rounded,
          selected: page == 'SETTINGS',
          onTap: () => onSelected('SETTINGS'),
        ),
        const SizedBox(height: 5),
        const Text(
          'AROS RC',
          style: TextStyle(
            fontSize: 7,
            color: Color(0xff5e6482),
            letterSpacing: 1,
          ),
        ),
      ],
    ),
  );
}

class _TenFootNavItem extends StatelessWidget {
  const _TenFootNavItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 31,
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0x2aff8a1a) : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: selected ? const Color(0xffff8a1a) : Colors.transparent,
              width: 2,
            ),
          ),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 13,
              color: selected
                  ? const Color(0xffffa23e)
                  : const Color(0xff8f95ae),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                style: TextStyle(
                  fontSize: 7.2,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .35,
                  color: selected
                      ? const Color(0xffffc57d)
                      : const Color(0xff9298b0),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _TenFootHome extends StatelessWidget {
  const _TenFootHome({
    required this.activity,
    required this.sourceName,
    required this.recent,
    required this.onOpenLive,
    required this.onResume,
    required this.onPlayDemo,
    this.now,
  });

  final String activity;
  final String sourceName;
  final List<ArosRecentPlay> recent;
  final VoidCallback onOpenLive;
  final ValueChanged<ArosRecentPlay> onResume;
  final VoidCallback onPlayDemo;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final latest = recent.isEmpty ? null : recent.first;
    final currentTime = now ?? DateTime.now();
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff151624), Color(0xff090b12), Color(0xff06070c)],
        ),
      ),
      child: Stack(
        children: [
          const Positioned.fill(
            child: CustomPaint(painter: _HomeGlowPainter()),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 17, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      _shortTime(currentTime),
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Color(0xffe7e8ef),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        activity,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 8.5,
                          color: Color(0xff8e94ab),
                        ),
                      ),
                    ),
                    const _TopAction(
                      icon: Icons.search_rounded,
                      label: 'Search',
                    ),
                    const SizedBox(width: 5),
                    const _TopAction(
                      icon: Icons.notifications_none_rounded,
                      label: 'Notifications',
                    ),
                    const SizedBox(width: 7),
                    const CircleAvatar(
                      radius: 10,
                      backgroundColor: Color(0xffff8a1a),
                      child: Icon(
                        Icons.person_rounded,
                        size: 12,
                        color: Colors.black,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  flex: 7,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(18, 15, 14, 13),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: const Color(0x2affffff)),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Color(0xd92b3544),
                          Color(0xcc17212b),
                          Color(0xee090b10),
                        ],
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 18,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Stack(
                      children: [
                        const Positioned(
                          right: 8,
                          top: 0,
                          bottom: 0,
                          width: 205,
                          child: CustomPaint(painter: _HeroPainter()),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 310,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  latest == null
                                      ? 'LIVE TELEVISION'
                                      : 'CONTINUE WATCHING',
                                  style: const TextStyle(
                                    color: Color(0xffffa23e),
                                    fontSize: 8,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.4,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  latest?.name ?? sourceName,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 23,
                                    height: .98,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -.35,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  latest == null
                                      ? 'One guide for antenna tuners and legal IPTV sources. Pick a channel with the mouse, remote, or keyboard.'
                                      : '${latest.sourceName} · ${_relativeTime(latest.playedAt, currentTime)}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 9,
                                    height: 1.3,
                                    color: Color(0xffc2c6d3),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    FilledButton.icon(
                                      onPressed: latest == null
                                          ? onOpenLive
                                          : () => onResume(latest),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: Colors.white,
                                        foregroundColor: const Color(
                                          0xff111217,
                                        ),
                                        minimumSize: const Size(105, 29),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                        size: 15,
                                      ),
                                      label: Text(
                                        latest == null
                                            ? 'OPEN GUIDE'
                                            : 'RESUME',
                                        style: const TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    OutlinedButton.icon(
                                      onPressed: onOpenLive,
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(94, 29),
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.grid_view_rounded,
                                        size: 13,
                                      ),
                                      label: const Text(
                                        'CHANNELS',
                                        style: TextStyle(fontSize: 8),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const _SectionTitle('WATCH', 'ALL SOURCES'),
                const SizedBox(height: 6),
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Expanded(
                        child: _SourceTile(
                          title: sourceName,
                          caption: 'LIVE TV',
                          icon: Icons.live_tv_rounded,
                          color: const Color(0xffff8a1a),
                          onTap: onOpenLive,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: _SourceTile(
                          title: 'HDHomeRun',
                          caption: 'NETWORK TUNER',
                          icon: Icons.sensors_rounded,
                          color: const Color(0xff37a7ff),
                          onTap: onOpenLive,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: _SourceTile(
                          title: 'M3U / IPTV',
                          caption: 'PLAYLISTS',
                          icon: Icons.playlist_play_rounded,
                          color: const Color(0xffb875ff),
                          onTap: onOpenLive,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: _SourceTile(
                          title: 'Local media',
                          caption: 'LIBRARY TEST',
                          icon: Icons.folder_rounded,
                          color: const Color(0xff46d7a1),
                          onTap: onPlayDemo,
                        ),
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

  static String _shortTime(DateTime value) {
    final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
    return '$hour:${value.minute.toString().padLeft(2, '0')} ${value.hour < 12 ? 'AM' : 'PM'}';
  }

  static String _relativeTime(DateTime value, DateTime now) {
    final elapsed = now.toUtc().difference(value);
    if (elapsed.inMinutes < 1) return 'just now';
    if (elapsed.inHours < 1) return '${elapsed.inMinutes} min ago';
    if (elapsed.inDays < 1) return '${elapsed.inHours} hr ago';
    return '${elapsed.inDays} day${elapsed.inDays == 1 ? '' : 's'} ago';
  }
}

class _TopAction extends StatelessWidget {
  const _TopAction({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: Icon(icon, size: 16, color: const Color(0xffc8cbd5)),
  );
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.title,
    required this.caption,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String title;
  final String caption;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(7),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: const Color(0x22ffffff)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withValues(alpha: .32), const Color(0xff11131a)],
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 6.5,
                    color: Color(0xff989db0),
                    letterSpacing: .5,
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

class _HomeGlowPainter extends CustomPainter {
  const _HomeGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final orange = Paint()
      ..shader =
          const RadialGradient(colors: [Color(0x44ff7619), Color(0x00ff7619)])
              .createShader(
                Rect.fromCircle(
                  center: Offset(size.width * .78, size.height * .2),
                  radius: size.width * .48,
                ),
              );
    canvas.drawRect(Offset.zero & size, orange);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _HeroPainter extends CustomPainter {
  const _HeroPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final glow = Paint()
      ..shader =
          const RadialGradient(
            colors: [Color(0x99ff8a1a), Color(0x33563a29), Color(0x0012161d)],
            stops: [0, .42, 1],
          ).createShader(
            Rect.fromCircle(
              center: Offset(size.width * .65, size.height * .46),
              radius: size.width * .55,
            ),
          );
    canvas.drawRect(Offset.zero & size, glow);
    final line = Paint()
      ..color = const Color(0x44ffffff)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8;
    for (var index = 0; index < 5; index++) {
      canvas.drawArc(
        Rect.fromCircle(
          center: Offset(size.width * .72, size.height * .55),
          radius: 20.0 + index * 17,
        ),
        -2.7,
        4.7,
        false,
        line,
      );
    }
    final screen = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        size.width * .48,
        size.height * .28,
        size.width * .42,
        size.height * .46,
      ),
      const Radius.circular(5),
    );
    canvas.drawRRect(screen, Paint()..color = const Color(0xdd0b0d13));
    canvas.drawRRect(screen, line);
    canvas.drawCircle(
      Offset(size.width * .69, size.height * .51),
      16,
      Paint()..color = const Color(0x44ff8a1a),
    );
    final play = Path()
      ..moveTo(size.width * .67, size.height * .45)
      ..lineTo(size.width * .67, size.height * .57)
      ..lineTo(size.width * .73, size.height * .51)
      ..close();
    canvas.drawPath(play, Paint()..color = const Color(0xfff4f4f5));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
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

class _NativePlayerSurface extends StatefulWidget {
  const _NativePlayerSurface({
    required this.activity,
    required this.sourceName,
    required this.programme,
    required this.now,
    required this.fullscreen,
    required this.onFullscreen,
    required this.onBack,
  });

  final String activity;
  final String sourceName;
  final ArosGuideProgramme? programme;
  final DateTime? now;
  final bool fullscreen;
  final VoidCallback onFullscreen;
  final VoidCallback onBack;

  @override
  State<_NativePlayerSurface> createState() => _NativePlayerSurfaceState();
}

class _NativePlayerSurfaceState extends State<_NativePlayerSurface> {
  Timer? _bannerTimer;
  bool _bannerVisible = true;

  @override
  void initState() {
    super.initState();
    _restartBannerTimer();
  }

  @override
  void didUpdateWidget(covariant _NativePlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity ||
        oldWidget.programme != widget.programme) {
      _showBanner();
    }
  }

  void _restartBannerTimer() {
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 7), () {
      if (mounted) setState(() => _bannerVisible = false);
    });
  }

  void _showBanner() {
    setState(() => _bannerVisible = true);
    _restartBannerTimer();
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentTime = widget.now ?? DateTime.now();
    final item = widget.programme;
    final elapsed = item == null
        ? 0.0
        : currentTime.toUtc().difference(item.start).inSeconds.toDouble();
    final duration = item == null
        ? 1.0
        : item.stop.difference(item.start).inSeconds.toDouble();
    final progress = (elapsed / duration).clamp(0.0, 1.0);
    return GestureDetector(
      onTap: _showBanner,
      behavior: HitTestBehavior.opaque,
      onDoubleTap: widget.onFullscreen,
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
            child: IgnorePointer(
              ignoring: !_bannerVisible,
              child: AnimatedOpacity(
                opacity: _bannerVisible ? 1 : 0,
                duration: const Duration(milliseconds: 260),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x88000000),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.live_tv,
                        size: 14,
                        color: Color(0xffffa53a),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'NOW PLAYING',
                              style: TextStyle(
                                fontSize: 6.5,
                                color: Color(0xffffa53a),
                                fontWeight: FontWeight.w900,
                                letterSpacing: .8,
                              ),
                            ),
                            Text(
                              item == null
                                  ? widget.activity
                                  : '${item.title}  ·  ${widget.activity}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (widget.sourceName.isNotEmpty)
                              Text(
                                widget.sourceName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 6.5,
                                  color: Color(0xffaeb2c0),
                                ),
                              ),
                            if (item != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: LinearProgressIndicator(
                                  value: progress,
                                  minHeight: 2,
                                  backgroundColor: const Color(0x44ffffff),
                                  color: const Color(0xffff8a1a),
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: widget.onFullscreen,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 30),
                        ),
                        child: Text(
                          widget.fullscreen ? 'WINDOWED' : 'FULLSCREEN',
                        ),
                      ),
                      TextButton.icon(
                        onPressed: widget.onBack,
                        icon: const Icon(Icons.arrow_back, size: 13),
                        label: const Text('BACK TO GUIDE'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ArosLiveTvPage extends StatefulWidget {
  const _ArosLiveTvPage({
    required this.onPlay,
    this.initialSnapshot,
    this.previewNow,
  });

  final void Function(
    ArosChannel channel,
    String sourceName,
    ArosGuideProgramme? programme,
  )
  onPlay;
  final ArosLiveTvSnapshot? initialSnapshot;
  final DateTime? previewNow;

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
  String _query = '';
  String _status = 'Add an M3U playlist to begin.';
  bool _loading = false;
  late DateTime _windowStart;
  final FocusNode _guideFocus = FocusNode(debugLabel: 'Live TV guide');

  @override
  void initState() {
    super.initState();
    _windowStart = _floorHalfHour(widget.previewNow ?? DateTime.now());
    final initial = widget.initialSnapshot;
    if (initial != null) {
      _snapshot = initial;
      _selected = initial.channels.firstOrNull;
      _status =
          '${initial.channels.length} channels from ${initial.source.name}';
      return;
    }
    // Let the first AROS frame reach Intuition before any filesystem or
    // network work begins.  Some native socket paths can take long enough to
    // make an otherwise healthy page look like a blank render failure.
    WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
  }

  @override
  void dispose() {
    _guideFocus.dispose();
    super.dispose();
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

  void _selectOffset(List<ArosChannel> visible, int offset) {
    if (visible.isEmpty) return;
    final current = _selected == null ? 0 : visible.indexOf(_selected!);
    final next = (current < 0 ? 0 : current + offset).clamp(
      0,
      visible.length - 1,
    );
    setState(() => _selected = visible[next]);
  }

  KeyEventResult _handleGuideKey(KeyEvent event, List<ArosChannel> visible) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _selectOffset(visible, 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _selectOffset(visible, -1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      setState(
        () => _windowStart = _windowStart.add(const Duration(minutes: 30)),
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      setState(
        () => _windowStart = _windowStart.subtract(const Duration(minutes: 30)),
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.select) {
      if (_selected != null) {
        widget.onPlay(
          _selected!,
          _selected!.sourceName.isEmpty
              ? _snapshot?.source.name ?? 'Live TV'
              : _selected!.sourceName,
          _programmeFor(_selected!, widget.previewNow ?? DateTime.now()),
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static DateTime _floorHalfHour(DateTime value) => DateTime(
    value.year,
    value.month,
    value.day,
    value.hour,
    value.minute < 30 ? 0 : 30,
  );

  ArosGuideProgramme? _programmeFor(ArosChannel channel, DateTime instant) {
    final schedule = _snapshot?.guide.scheduleFor(channel) ?? const [];
    return schedule.where((item) => item.isOnAt(instant.toUtc())).firstOrNull ??
        schedule.firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final guideNow = widget.previewNow ?? DateTime.now();
    final selectedProgramme = _selected == null
        ? null
        : _programmeFor(_selected!, guideNow);
    final groups = <String>['All'];
    if (snapshot != null) {
      groups.addAll(
        snapshot.channels.map((item) => item.group).toSet()..remove(''),
      );
    }
    final query = _query.trim().toLowerCase();
    final visible = snapshot == null
        ? const <ArosChannel>[]
        : snapshot.channels
              .where(
                (item) =>
                    (_group == 'All' || item.group == _group) &&
                    (query.isEmpty ||
                        item.name.toLowerCase().contains(query) ||
                        item.group.toLowerCase().contains(query)),
              )
              .toList();

    return Focus(
      focusNode: _guideFocus,
      autofocus: true,
      onKeyEvent: (_, event) => _handleGuideKey(event, visible),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xff171922), Color(0xff0b0c12), Color(0xff06070a)],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.live_tv_rounded,
                    size: 17,
                    color: Color(0xffff8a1a),
                  ),
                  const SizedBox(width: 7),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'LIVE GUIDE',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          letterSpacing: .3,
                        ),
                      ),
                      SizedBox(
                        width: 205,
                        child: Text(
                          _status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 7.5,
                            color: Color(0xff9298ac),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  const Spacer(),
                  SizedBox(
                    width: 115,
                    height: 27,
                    child: TextField(
                      onChanged: (value) => setState(() => _query = value),
                      style: const TextStyle(fontSize: 8),
                      decoration: InputDecoration(
                        hintText: 'Find channel',
                        hintStyle: const TextStyle(
                          fontSize: 8,
                          color: Color(0xff777d91),
                        ),
                        prefixIcon: const Icon(Icons.search_rounded, size: 13),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 6),
                        filled: true,
                        fillColor: const Color(0x66181a22),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  _GuideAction(
                    tooltip: 'Find HDHomeRun tuner',
                    icon: Icons.sensors_rounded,
                    onPressed: _loading ? null : _findHdhomerun,
                  ),
                  _GuideAction(
                    tooltip: snapshot == null ? 'Add playlist' : 'Edit source',
                    icon: Icons.playlist_add_rounded,
                    onPressed: _loading ? null : _showSourceDialog,
                  ),
                  _GuideAction(
                    tooltip: 'Refresh guide',
                    icon: Icons.refresh_rounded,
                    onPressed: _loading || snapshot == null
                        ? null
                        : () => _load(snapshot.source),
                  ),
                  const SizedBox(width: 3),
                  FilledButton.icon(
                    onPressed: _selected == null
                        ? null
                        : () => widget.onPlay(
                            _selected!,
                            _selected!.sourceName.isEmpty
                                ? snapshot?.source.name ?? 'Live TV'
                                : _selected!.sourceName,
                            _programmeFor(_selected!, guideNow),
                          ),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(78, 27),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      backgroundColor: const Color(0xffff8a1a),
                      foregroundColor: Colors.black,
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 14),
                    label: const Text(
                      'WATCH',
                      style: TextStyle(
                        fontSize: 7.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _GuidePreview(
                channel: _selected,
                programme: selectedProgramme,
                sourceName: _selected?.sourceName.isNotEmpty == true
                    ? _selected!.sourceName
                    : snapshot?.source.name ?? '',
                now: guideNow,
                onPlay: _selected == null
                    ? null
                    : () => widget.onPlay(
                        _selected!,
                        _selected!.sourceName.isEmpty
                            ? snapshot?.source.name ?? 'Live TV'
                            : _selected!.sourceName,
                        selectedProgramme,
                      ),
              ),
              const SizedBox(height: 5),
              SizedBox(
                height: 30,
                child: Row(
                  children: [
                    for (var offset = -1; offset <= 4; offset++) ...[
                      Expanded(
                        child: _GuideDay(
                          date: guideNow.add(Duration(days: offset)),
                          selected: _sameDay(
                            _windowStart,
                            guideNow.add(Duration(days: offset)),
                          ),
                          onTap: () {
                            final day = guideNow.add(Duration(days: offset));
                            setState(() {
                              _windowStart = offset == 0
                                  ? _floorHalfHour(guideNow)
                                  : DateTime(day.year, day.month, day.day, 12);
                            });
                          },
                        ),
                      ),
                      if (offset < 4) const SizedBox(width: 3),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: 25,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: groups.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 4),
                  itemBuilder: (context, index) {
                    final group = groups[index];
                    return ChoiceChip(
                      label: Text(group.toUpperCase()),
                      selected: _group == group,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      labelStyle: const TextStyle(
                        fontSize: 7,
                        fontWeight: FontWeight.w700,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      onSelected: (_) => setState(() {
                        _group = group;
                        final matches = snapshot?.channels.where(
                          (item) => group == 'All' || item.group == group,
                        );
                        if (matches != null && matches.isNotEmpty) {
                          _selected = matches.first;
                        }
                      }),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _ProgrammeGuideGrid(
                  channels: visible,
                  guide: snapshot?.guide ?? const ArosGuide(),
                  windowStart: _windowStart,
                  now: guideNow,
                  selected: _selected,
                  onSelected: (channel) => setState(() => _selected = channel),
                  onPlay: (channel) => widget.onPlay(
                    channel,
                    channel.sourceName.isEmpty
                        ? snapshot?.source.name ?? 'Live TV'
                        : channel.sourceName,
                    _programmeFor(channel, guideNow),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

class _GuidePreview extends StatelessWidget {
  const _GuidePreview({
    required this.channel,
    required this.programme,
    required this.sourceName,
    required this.now,
    required this.onPlay,
  });

  final ArosChannel? channel;
  final ArosGuideProgramme? programme;
  final String sourceName;
  final DateTime now;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final item = programme;
    final elapsed = item == null
        ? 0.0
        : now.toUtc().difference(item.start).inSeconds.toDouble();
    final duration = item == null
        ? 1.0
        : item.stop.difference(item.start).inSeconds.toDouble();
    return SizedBox(
      height: 49,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xff272129), Color(0xff151821)],
          ),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0x33ff8a1a)),
        ),
        child: Row(
          children: [
            Container(
              width: 78,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff5a2a27), Color(0xff17121b)],
                ),
                borderRadius: BorderRadius.horizontal(left: Radius.circular(5)),
              ),
              child: const Icon(
                Icons.live_tv_rounded,
                size: 24,
                color: Color(0xffffa353),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    channel == null ? 'Choose a channel' : channel!.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item == null
                        ? 'Programme information unavailable'
                        : '${item.title}  ·  ${_clock(item.start)}–${_clock(item.stop)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 7.2,
                      color: Color(0xffc4c7d2),
                    ),
                  ),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: (elapsed / duration).clamp(0.0, 1.0),
                    minHeight: 2,
                    backgroundColor: const Color(0x33ffffff),
                    color: const Color(0xffff8a1a),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 9),
            if (sourceName.isNotEmpty)
              Container(
                constraints: const BoxConstraints(maxWidth: 92),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0x1fffffff),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  sourceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 6.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            const SizedBox(width: 6),
            IconButton.filled(
              tooltip: 'Watch selected channel',
              onPressed: onPlay,
              icon: const Icon(Icons.play_arrow_rounded, size: 16),
              style: IconButton.styleFrom(
                backgroundColor: const Color(0xffff8a1a),
                foregroundColor: Colors.black,
                minimumSize: const Size(34, 34),
              ),
            ),
            const SizedBox(width: 7),
          ],
        ),
      ),
    );
  }

  static String _clock(DateTime value) {
    final local = value.toLocal();
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    return '$hour:${local.minute.toString().padLeft(2, '0')}';
  }
}

class _GuideAction extends StatelessWidget {
  const _GuideAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 29,
    height: 27,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      iconSize: 14,
      icon: Icon(icon),
    ),
  );
}

class _GuideDay extends StatelessWidget {
  const _GuideDay({
    required this.date,
    required this.selected,
    required this.onTap,
  });

  final DateTime date;
  final bool selected;
  final VoidCallback onTap;

  static const _weekdays = <String>[
    'MON',
    'TUE',
    'WED',
    'THU',
    'FRI',
    'SAT',
    'SUN',
  ];

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(5),
    child: Container(
      decoration: BoxDecoration(
        color: selected ? const Color(0x2aff8a1a) : const Color(0x3d171922),
        border: Border(
          bottom: BorderSide(
            color: selected ? const Color(0xffff8a1a) : Colors.transparent,
            width: 2,
          ),
        ),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            _weekdays[date.weekday - 1],
            style: TextStyle(
              fontSize: 6.5,
              fontWeight: FontWeight.w700,
              color: selected
                  ? const Color(0xffffab52)
                  : const Color(0xff9297aa),
            ),
          ),
          Text(
            '${date.month}/${date.day}',
            style: const TextStyle(fontSize: 7.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    ),
  );
}

class _ProgrammeGuideGrid extends StatelessWidget {
  const _ProgrammeGuideGrid({
    required this.channels,
    required this.guide,
    required this.windowStart,
    required this.now,
    required this.selected,
    required this.onSelected,
    required this.onPlay,
  });

  final List<ArosChannel> channels;
  final ArosGuide guide;
  final DateTime windowStart;
  final DateTime now;
  final ArosChannel? selected;
  final ValueChanged<ArosChannel> onSelected;
  final ValueChanged<ArosChannel> onPlay;

  static const double _channelWidth = 124;
  static const double _headerHeight = 26;
  static const double _rowHeight = 47;
  static const int _slotCount = 3;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final programmeWidth = (constraints.maxWidth - _channelWidth).clamp(
        240.0,
        1200.0,
      );
      final slotWidth = programmeWidth / _slotCount;
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xb8090a0f),
            border: Border.all(color: const Color(0x22ffffff)),
          ),
          child: Column(
            children: [
              SizedBox(
                height: _headerHeight,
                child: Row(
                  children: [
                    Container(
                      width: _channelWidth,
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      alignment: Alignment.centerLeft,
                      color: const Color(0xff15171f),
                      child: const Text(
                        'CHANNELS',
                        style: TextStyle(
                          fontSize: 7,
                          fontWeight: FontWeight.w800,
                          letterSpacing: .8,
                        ),
                      ),
                    ),
                    for (var index = 0; index < _slotCount; index++)
                      Container(
                        width: slotWidth,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        alignment: Alignment.centerLeft,
                        decoration: const BoxDecoration(
                          color: Color(0xff171922),
                          border: Border(
                            left: BorderSide(color: Color(0x22ffffff)),
                          ),
                        ),
                        child: Text(
                          _clock(
                            windowStart.add(Duration(minutes: index * 30)),
                          ),
                          style: TextStyle(
                            fontSize: 8,
                            fontWeight: FontWeight.w800,
                            color: index == 0
                                ? const Color(0xffffa54b)
                                : const Color(0xffd1d3dc),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: channels.isEmpty
                    ? const Center(
                        child: Text(
                          'No channels match this view',
                          style: TextStyle(
                            fontSize: 9,
                            color: Color(0xff8d92a5),
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: channels.length,
                        itemExtent: _rowHeight,
                        itemBuilder: (context, index) {
                          final channel = channels[index];
                          return _ProgrammeGuideRow(
                            channel: channel,
                            schedule: guide.scheduleFor(channel),
                            windowStart: windowStart,
                            now: now,
                            programmeWidth: programmeWidth,
                            selected: identical(channel, selected),
                            onSelected: () => onSelected(channel),
                            onPlay: () => onPlay(channel),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );

  static String _clock(DateTime value) {
    final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
    return '$hour:${value.minute.toString().padLeft(2, '0')} ${value.hour < 12 ? 'AM' : 'PM'}';
  }
}

class _ProgrammeGuideRow extends StatelessWidget {
  const _ProgrammeGuideRow({
    required this.channel,
    required this.schedule,
    required this.windowStart,
    required this.now,
    required this.programmeWidth,
    required this.selected,
    required this.onSelected,
    required this.onPlay,
  });

  final ArosChannel channel;
  final List<ArosGuideProgramme> schedule;
  final DateTime windowStart;
  final DateTime now;
  final double programmeWidth;
  final bool selected;
  final VoidCallback onSelected;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final utcStart = windowStart.toUtc();
    final utcEnd = utcStart.add(const Duration(minutes: 90));
    final visible = schedule.where(
      (item) => item.stop.isAfter(utcStart) && item.start.isBefore(utcEnd),
    );
    final currentInstant = now.toUtc();
    final nowMinutes = currentInstant.difference(utcStart).inSeconds / 60;
    return SizedBox(
      height: _ProgrammeGuideGrid._rowHeight,
      child: Row(
        children: [
          GestureDetector(
            onTap: onSelected,
            onDoubleTap: onPlay,
            child: Container(
              width: _ProgrammeGuideGrid._channelWidth,
              padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
              decoration: BoxDecoration(
                color: selected
                    ? const Color(0x36ff8a1a)
                    : const Color(0xff11131a),
                border: const Border(
                  top: BorderSide(color: Color(0x18ffffff)),
                  right: BorderSide(color: Color(0x22ffffff)),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 25,
                    height: 25,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xff242731),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      channel.id.isEmpty ? 'TV' : channel.id,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      style: const TextStyle(
                        fontSize: 6.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          channel.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 8,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          channel.sourceName.isEmpty
                              ? channel.group
                              : '${channel.group} · ${channel.sourceName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 6.5,
                            color: Color(0xff858b9d),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Watch ${channel.name}',
                    onPressed: onPlay,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 19,
                      height: 24,
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 13),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            width: programmeWidth,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Row(
                    children: [
                      for (var index = 0; index < 3; index++)
                        Expanded(
                          child: Container(
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0x18ffffff)),
                                left: BorderSide(color: Color(0x14ffffff)),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (visible.isEmpty)
                  Positioned.fill(
                    child: GestureDetector(
                      onTap: onSelected,
                      onDoubleTap: onPlay,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.centerLeft,
                        child: const Text(
                          'Guide information unavailable',
                          style: TextStyle(
                            fontSize: 7.5,
                            color: Color(0xff656a79),
                          ),
                        ),
                      ),
                    ),
                  ),
                for (final programme in visible)
                  Positioned(
                    left: _position(programme.start, utcStart, programmeWidth),
                    width: _width(programme, utcStart, utcEnd, programmeWidth),
                    top: 3,
                    bottom: 3,
                    child: GestureDetector(
                      onTap: onSelected,
                      onDoubleTap: onPlay,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: programme.isOnAt(currentInstant)
                              ? const Color(0xff5a2631)
                              : selected
                              ? const Color(0xff292d38)
                              : const Color(0xff20232c),
                          border: Border.all(
                            color: programme.isOnAt(currentInstant)
                                ? const Color(0xffff8a6b)
                                : const Color(0x22ffffff),
                          ),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              programme.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 7.8,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              _timeRange(programme),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 6.2,
                                color: Color(0xff9da2b2),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (nowMinutes >= 0 && nowMinutes <= 90)
                  Positioned(
                    left: nowMinutes / 90 * programmeWidth,
                    top: 0,
                    bottom: 0,
                    child: Container(
                      width: 1.5,
                      color: const Color(0xffff3f73),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static double _position(DateTime start, DateTime windowStart, double width) {
    final minutes = start.difference(windowStart).inSeconds / 60;
    return (minutes.clamp(0, 90) / 90 * width).toDouble();
  }

  static double _width(
    ArosGuideProgramme programme,
    DateTime windowStart,
    DateTime windowEnd,
    double width,
  ) {
    final start = programme.start.isBefore(windowStart)
        ? windowStart
        : programme.start;
    final stop = programme.stop.isAfter(windowEnd) ? windowEnd : programme.stop;
    final minutes = stop.difference(start).inSeconds / 60;
    return (minutes / 90 * width).clamp(34.0, width).toDouble();
  }

  static String _timeRange(ArosGuideProgramme programme) =>
      '${_clock(programme.start.toLocal())}–${_clock(programme.stop.toLocal())}';

  static String _clock(DateTime value) {
    final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
    return '$hour:${value.minute.toString().padLeft(2, '0')}';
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

class _Wordmark extends StatelessWidget {
  const _Wordmark();
  @override
  Widget build(BuildContext context) => const Row(
    children: [
      CustomPaint(size: Size(16, 16), painter: _HelmPainter()),
      SizedBox(width: 4),
      Text(
        'VYSE\nTV',
        style: TextStyle(
          fontSize: 9,
          height: .85,
          fontWeight: FontWeight.w900,
          letterSpacing: 1,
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
