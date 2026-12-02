// Native AROS entry point for the ten-foot media center.
//
// This shell depends on Flutter, flutter_svg (app logos) and the small AROS
// libraries next to it. Everything on screen is reachable with the arrow keys,
// Enter/Select and Escape/Backspace as well as with the mouse.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'aros_apps/models.dart';
import 'aros_apps/repository.dart';
import 'aros_live_tv/controller.dart';
import 'aros_live_tv/models.dart';
import 'aros_live_tv/repository.dart';
import 'aros_playback_history.dart';

const _pageHome = 'HOME';
const _pageLive = 'LIVE TV';
const _pageGuide = 'GUIDE';
const _pageMovies = 'MOVIES';
const _pageShows = 'SHOWS';
const _pageApps = 'APPS';
const _pageMedia = 'MY MEDIA';
const _pageSettings = 'SETTINGS';

const _railPages = <(String, String, IconData)>[
  (_pageHome, 'Home', Icons.home_rounded),
  (_pageLive, 'Live TV', Icons.live_tv_rounded),
  (_pageGuide, 'Guide', Icons.view_list_rounded),
  (_pageMovies, 'Movies', Icons.movie_rounded),
  (_pageShows, 'Shows', Icons.tv_rounded),
  (_pageApps, 'Apps', Icons.apps_rounded),
  (_pageMedia, 'My Media', Icons.folder_rounded),
];

const _allPages = <String>[
  _pageHome,
  _pageLive,
  _pageGuide,
  _pageMovies,
  _pageShows,
  _pageApps,
  _pageMedia,
  _pageSettings,
];

const _accent = Color(0xffff8a1a);
const _accentSoft = Color(0xffffa23e);
const _muted = Color(0xff9aa0b6);

void main(List<String> arguments) {
  final startPage = Platform.environment['VYSETV_START_PAGE'];
  final liveTv = startPage == 'LIVE_TV' || arguments.contains('--live-tv');
  final guide = startPage == 'GUIDE' || arguments.contains('--guide');
  final nativePlayer = arguments.contains('--native-player');
  final playerTitle = arguments
      .where((value) => value.startsWith('--player-title='))
      .map((value) => value.substring('--player-title='.length))
      .firstOrNull;
  runApp(
    VyseArosApp(
      initialPage: liveTv
          ? _pageLive
          : guide
          ? _pageGuide
          : _pageHome,
      initialPlayer: nativePlayer,
      initialPlayerTitle: playerTitle,
    ),
  );
}

bool _isSelectKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.select ||
    key == LogicalKeyboardKey.gameButtonA;

bool _isBackKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.escape ||
    key == LogicalKeyboardKey.backspace ||
    key == LogicalKeyboardKey.goBack ||
    key == LogicalKeyboardKey.browserBack ||
    key == LogicalKeyboardKey.gameButtonB;

TraversalDirection? _arrowDirection(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.arrowLeft
    ? TraversalDirection.left
    : key == LogicalKeyboardKey.arrowRight
    ? TraversalDirection.right
    : key == LogicalKeyboardKey.arrowUp
    ? TraversalDirection.up
    : key == LogicalKeyboardKey.arrowDown
    ? TraversalDirection.down
    : null;

bool _isTyping(FocusNode? node) =>
    node?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

/// Whether a text field still needs this arrow key to move its caret. Left
/// at the start of the text and Right at its end leave the field instead.
bool _caretNeeds(FocusNode? node, TraversalDirection direction) {
  final field = node?.context?.findAncestorStateOfType<EditableTextState>();
  if (field == null) return false;
  final value = field.textEditingValue;
  final selection = value.selection;
  if (direction == TraversalDirection.left) {
    return !selection.isValid || !selection.isCollapsed || selection.start > 0;
  }
  if (direction == TraversalDirection.right) {
    return !selection.isValid ||
        !selection.isCollapsed ||
        selection.end < value.text.length;
  }
  return false;
}

class VyseArosApp extends StatelessWidget {
  const VyseArosApp({
    super.key,
    this.initialPage = _pageHome,
    this.initialPlayer = false,
    this.initialPlayerTitle,
    this.previewLiveSnapshot,
    this.previewNow,
    this.appsRepository,
    this.videoRepository,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;
  final ArosLiveTvSnapshot? previewLiveSnapshot;
  final DateTime? previewNow;
  final ArosAppsRepository? appsRepository;
  final ArosVideoRepository? videoRepository;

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
    builder: (context, child) => _TenFootScale(child: child!),
    home: _MediaHome(
      initialPage: _allPages.contains(initialPage) ? initialPage : _pageHome,
      initialPlayer: initialPlayer,
      initialPlayerTitle: initialPlayerTitle,
      previewLiveSnapshot: previewLiveSnapshot,
      previewNow: previewNow,
      appsRepository: appsRepository,
      videoRepository: videoRepository,
    ),
  );
}

/// Lays the interface out on a canvas that is never smaller than 640x360 and
/// scales it to the window, so nothing is cut off in a small window and
/// everything grows with a large screen. The native window reports one
/// logical pixel per device pixel at every size.
class _TenFootScale extends StatelessWidget {
  const _TenFootScale({required this.child});

  final Widget child;

  static const double _designWidth = 640;
  static const double _designHeight = 360;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final height = constraints.maxHeight;
      if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
        return child;
      }
      final scale = math.min(width / _designWidth, height / _designHeight);
      if ((scale - 1).abs() < 0.001) return child;
      final size = Size(width / scale, height / scale);
      return FittedBox(
        fit: BoxFit.fill,
        child: SizedBox.fromSize(
          size: size,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(size: size),
            child: child,
          ),
        ),
      );
    },
  );
}

/// A control that works the same with the mouse, a keyboard and a remote: it
/// takes focus, shows a ring while focused and is pressed with Enter/Select.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.onPressed,
    required this.builder,
    this.focusNode,
    this.radius = 7,
  });

  final VoidCallback? onPressed;
  final Widget Function(BuildContext context, bool focused) builder;
  final FocusNode? focusNode;
  final double radius;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  FocusNode? _ownNode;
  bool _focused = false;

  FocusNode get _node => widget.focusNode ?? (_ownNode ??= FocusNode());

  @override
  void dispose() {
    _ownNode?.dispose();
    super.dispose();
  }

  void _onFocusChange(bool focused) {
    if (!mounted) return;
    setState(() => _focused = focused);
    if (focused) {
      Scrollable.ensureVisible(
        context,
        alignment: .5,
        duration: const Duration(milliseconds: 120),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = widget.onPressed;
    return Focus(
      focusNode: _node,
      canRequestFocus: onPressed != null,
      onFocusChange: _onFocusChange,
      onKeyEvent: (_, event) {
        if (onPressed != null &&
            event is KeyDownEvent &&
            _isSelectKey(event.logicalKey)) {
          onPressed();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: onPressed == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed == null
              ? null
              : () {
                  _node.requestFocus();
                  onPressed();
                },
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(
                color: _focused ? Colors.white : Colors.transparent,
                width: 2,
              ),
            ),
            child: widget.builder(context, _focused),
          ),
        ),
      ),
    );
  }
}

/// Arrow keys and Back inside a dialog, including from its text fields.
class _DialogKeys extends StatelessWidget {
  const _DialogKeys({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      final key = event.logicalKey;
      final focus = FocusManager.instance.primaryFocus;
      final typing = _isTyping(focus);
      if (_isBackKey(key)) {
        if (typing && key == LogicalKeyboardKey.backspace) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) Navigator.maybePop(context);
        return KeyEventResult.handled;
      }
      final direction = _arrowDirection(key);
      if (direction == null) return KeyEventResult.ignored;
      if (_caretNeeds(focus, direction)) return KeyEventResult.ignored;
      focus?.focusInDirection(direction);
      return KeyEventResult.handled;
    },
    child: child,
  );
}

class _MediaHome extends StatefulWidget {
  const _MediaHome({
    required this.initialPage,
    required this.initialPlayer,
    this.initialPlayerTitle,
    this.previewLiveSnapshot,
    this.previewNow,
    this.appsRepository,
    this.videoRepository,
  });

  final String initialPage;
  final bool initialPlayer;
  final String? initialPlayerTitle;
  final ArosLiveTvSnapshot? previewLiveSnapshot;
  final DateTime? previewNow;
  final ArosAppsRepository? appsRepository;
  final ArosVideoRepository? videoRepository;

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
  late final ArosLiveTvController _live = ArosLiveTvController(
    initialSnapshot: widget.previewLiveSnapshot,
  );
  late final ArosAppsRepository _appsRepository =
      widget.appsRepository ?? ArosAppsRepository();
  late final ArosVideoRepository _videoRepository =
      widget.videoRepository ?? ArosVideoRepository();

  final _railScope = FocusScopeNode(debugLabel: 'rail');
  final _playerScope = FocusScopeNode(debugLabel: 'player');
  final _pageScopes = <String, FocusScopeNode>{
    for (final page in _allPages) page: FocusScopeNode(debugLabel: page),
  };
  final _railNodes = <String, FocusNode>{
    for (final page in _allPages) page: FocusNode(debugLabel: 'rail $page'),
  };
  final _firstFocus = <String, FocusNode>{
    for (final page in _allPages) page: FocusNode(debugLabel: 'first $page'),
  };

  /// Pages the viewer came from, and whether they left each from the rail.
  final _backStack = <(String, bool)>[];
  late final Set<String> _visited = <String>{_page};

  List<ArosRecentPlay> _recent = const <ArosRecentPlay>[];
  List<ArosApp> _apps = const <ArosApp>[];
  bool _appsLoaded = false;
  String _notice = '';
  late String _activity = widget.initialPlayer
      ? widget.initialPlayerTitle ?? 'Video'
      : '';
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
    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      'vysetv/web-state',
      (data) async {
        if (data != null) {
          _applyWebState(
            utf8.decode(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            ),
          );
        }
        return null;
      },
    );
    _live.addListener(_onLiveChanged);
    _loadHomeData();
    _loadApps();
    _sendWindowCommand('query').then(_applyWindowState);
    // Let the first frame reach the screen before any file or network work
    // begins; a slow read must not look like a blank window.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusContent();
      _live.restore(savedOnly: true);
    });
  }

  @override
  void dispose() {
    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      'vysetv/window-state',
      null,
    );
    _live
      ..removeListener(_onLiveChanged)
      ..dispose();
    _railScope.dispose();
    _playerScope.dispose();
    for (final node in <FocusNode>[
      ..._pageScopes.values,
      ..._railNodes.values,
      ..._firstFocus.values,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  void _onLiveChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadHomeData() async {
    final recent = await _history.load();
    if (mounted) setState(() => _recent = recent);
  }

  Future<void> _loadApps() async {
    final apps = await _appsRepository.list();
    if (!mounted) return;
    setState(() {
      _apps = apps;
      _appsLoaded = true;
    });
  }

  // An app shown inside the media center: the runner draws it into texture 2
  // and takes the keys and the pointer itself until the viewer leaves it.
  bool _webActive = false;
  bool _webShown = false;
  bool _webKeyboard = false;
  String _webName = '';

  void _sendToWeb(String command) {
    ServicesBinding.instance.defaultBinaryMessenger.send(
      'vysetv/web',
      ByteData.sublistView(Uint8List.fromList(utf8.encode(command))),
    );
  }

  void _applyWebState(String state) {
    if (!mounted) return;
    setState(() {
      if (state == 'shown') {
        _webShown = true;
      } else if (state == 'keyboard:1') {
        _webKeyboard = true;
      } else if (state == 'keyboard:0') {
        _webKeyboard = false;
      } else if (state == 'closed') {
        _webActive = false;
        _webShown = false;
        _webKeyboard = false;
      } else if (state.startsWith('failed:')) {
        final reason = state.substring(7);
        _notice = reason.isEmpty
            ? '$_webName could not be opened.'
            : '$_webName could not be opened. $reason';
        _webActive = false;
        _webShown = false;
      }
    });
  }

  Future<void> _launchApp(ArosApp app) async {
    setState(() => _notice = 'Opening ${app.name}…');
    final result = await _appsRepository.launch(app.id);
    if (!mounted) return;
    setState(() {
      if (result.ok && result.embedded) {
        _webActive = true;
        _webShown = false;
        _webKeyboard = false;
        _webName = app.name;
      }
      _notice = result.ok
          ? ''
          : result.error.isEmpty
          ? '${app.name} could not be opened.'
          : '${app.name} could not be opened. ${result.error}';
    });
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
    _focusContentSoon();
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

  void _playSample() {
    setState(() {
      _activity = 'Sample video';
      _playingSource = '';
      _playingProgramme = null;
      _playerActive = true;
    });
    _focusContentSoon();
    _sendPlayerCommand('play-uri:T:vyse-demo.mp4');
  }

  // Focus and page movement ------------------------------------------------

  FocusScopeNode get _contentScope =>
      _playerActive ? _playerScope : _pageScopes[_page]!;

  /// Moves focus into the visible page (or the player), back to where the
  /// viewer last was there. A page with nothing to select leaves focus on
  /// the rail so the focus ring never disappears.
  void _focusContent() {
    final scope = _contentScope;
    if (scope.context == null || scope.traversalDescendants.isEmpty) {
      if (!_playerActive) _focusRail(_page);
      return;
    }
    if (scope.focusedChild != null) {
      scope.requestFocus();
      return;
    }
    final first = _playerActive ? null : _firstFocus[_page];
    if (first != null && first.context != null && first.canRequestFocus) {
      first.requestFocus();
    } else {
      scope.requestFocus();
      scope.nextFocus();
    }
  }

  void _focusContentSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusContent();
    });
  }

  void _focusRail(String page) {
    final node = _railNodes[page];
    if (node != null && node.context != null) node.requestFocus();
  }

  void _openPage(String page, {required bool fromRail}) {
    if (page != _page) {
      _backStack.add((_page, fromRail));
      if (_backStack.length > 16) _backStack.removeAt(0);
      setState(() {
        _page = page;
        _visited.add(page);
      });
    }
    _focusContentSoon();
  }

  void _goBack() {
    if (_playerActive) {
      _leavePlayer();
      return;
    }
    if (_backStack.isEmpty && _page == _pageHome) {
      if (!_railScope.hasFocus) _focusRail(_page);
      return;
    }
    final leaving = _page;
    final (page, fromRail) = _backStack.isEmpty
        ? (_pageHome, true)
        : _backStack.removeLast();
    setState(() {
      _page = page;
      _visited.add(page);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (fromRail) {
        _focusRail(leaving);
      } else {
        _focusContent();
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final focus = FocusManager.instance.primaryFocus;
    final typing = _isTyping(focus);
    if (_isBackKey(key)) {
      if (typing) {
        if (key == LogicalKeyboardKey.backspace) return KeyEventResult.ignored;
        focus?.focusInDirection(TraversalDirection.down);
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent) _goBack();
      return KeyEventResult.handled;
    }
    final direction = _arrowDirection(key);
    if (direction == null) return KeyEventResult.ignored;
    if (_caretNeeds(focus, direction)) return KeyEventResult.ignored;
    if (_playerActive) {
      focus?.focusInDirection(direction);
      return KeyEventResult.handled;
    }
    if (_railScope.hasFocus) {
      if (direction == TraversalDirection.right) {
        _focusContent();
      } else if (direction != TraversalDirection.left) {
        focus?.focusInDirection(direction);
      }
      return KeyEventResult.handled;
    }
    final moved = focus?.focusInDirection(direction) ?? false;
    if (!moved && direction == TraversalDirection.left) _focusRail(_page);
    return KeyEventResult.handled;
  }

  // Build -------------------------------------------------------------------

  Widget _buildPage(String page) {
    final now = widget.previewNow;
    switch (page) {
      case _pageLive:
      case _pageGuide:
        return _ArosLiveTvPage(
          controller: _live,
          guideMode: page == _pageGuide,
          listFocus: _firstFocus[page]!,
          onPlay: _playLive,
          previewNow: now,
        );
      case _pageMovies:
        return _ComingSoonPage(
          title: 'Movies',
          icon: Icons.movie_rounded,
          headline: 'No movies yet',
          detail: 'Movies from your apps and from My Media will show up here.',
          onOpenApps: () => _openPage(_pageApps, fromRail: false),
          onOpenMedia: () => _openPage(_pageMedia, fromRail: false),
        );
      case _pageShows:
        return _ComingSoonPage(
          title: 'Shows',
          icon: Icons.tv_rounded,
          headline: 'No shows yet',
          detail: 'Shows from your apps and from My Media will show up here.',
          onOpenApps: () => _openPage(_pageApps, fromRail: false),
          onOpenMedia: () => _openPage(_pageMedia, fromRail: false),
        );
      case _pageApps:
        return _AppsPage(
          apps: _apps,
          loaded: _appsLoaded,
          notice: _notice,
          onLaunch: _launchApp,
        );
      case _pageMedia:
        return _MyMediaPage(onPlaySample: _playSample);
      case _pageSettings:
        return _ArosSettingsPage(videoRepository: _videoRepository);
      default:
        final current = now ?? DateTime.now();
        final channels =
            _live.snapshot?.channels.take(20).toList(growable: false) ??
            const <ArosChannel>[];
        return _TenFootHome(
          activity: _notice.isEmpty ? _greeting(current) : _notice,
          recent: _recent,
          apps: _apps,
          onNow: <(ArosChannel, ArosGuideProgramme?)>[
            for (final channel in channels)
              (channel, _live.onNow(channel, current)),
          ],
          firstFocus: _firstFocus[_pageHome]!,
          onOpenLive: () => _openPage(_pageLive, fromRail: false),
          onOpenGuide: () => _openPage(_pageGuide, fromRail: false),
          onOpenApps: () => _openPage(_pageApps, fromRail: false),
          onOpenMedia: () => _openPage(_pageMedia, fromRail: false),
          onLaunchApp: _launchApp,
          onPlayChannel: (channel, programme) => _playLive(
            channel,
            channel.sourceName.isEmpty
                ? _live.snapshot?.source.name ?? 'Live TV'
                : channel.sourceName,
            programme,
          ),
          onResume: _resume,
          now: current,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final showRail = !(_playerActive && _fullscreen);
    if (_webActive) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: _webShown
            ? Stack(
                children: [
                  const Positioned.fill(child: Texture(textureId: 2)),
                  if (_webKeyboard)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: _WebKeyboard(
                        onText: (text) => _sendToWeb('text:$text'),
                        onKey: (key) => _sendToWeb('key:$key'),
                        onDone: () => _sendToWeb('keyboard:close'),
                      ),
                    ),
                ],
              )
            : Center(
                child: Text(
                  'Opening $_webName…',
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
      );
    }
    return Scaffold(
      body: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleKey,
        child: Row(
          children: [
            if (showRail)
              FocusScope(
                key: const ValueKey<String>('rail'),
                node: _railScope,
                child: _TenFootNavigation(
                  page: _page,
                  nodes: _railNodes,
                  onSelected: (page) => _openPage(page, fromRail: true),
                ),
              ),
            Expanded(
              key: const ValueKey<String>('content'),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final page in _allPages)
                    if (_visited.contains(page))
                      Offstage(
                        key: ValueKey<String>(page),
                        offstage: _playerActive || page != _page,
                        child: TickerMode(
                          enabled: !_playerActive && page == _page,
                          child: FocusScope(
                            node: _pageScopes[page],
                            child: _buildPage(page),
                          ),
                        ),
                      ),
                  if (_playerActive)
                    FocusScope(
                      key: const ValueKey<String>('player'),
                      node: _playerScope,
                      child: _NativePlayerSurface(
                        activity: _activity,
                        sourceName: _playingSource,
                        programme: _playingProgramme,
                        now: widget.previewNow,
                        fullscreen: _fullscreen,
                        onFullscreen: _toggleFullscreen,
                        onBack: _leavePlayer,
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

  void _leavePlayer() {
    if (_fullscreen) {
      _sendWindowCommand('windowed').then(_applyWindowState);
    }
    _sendPlayerCommand('stop');
    setState(() {
      _fullscreen = false;
      _playerActive = false;
    });
    _focusContentSoon();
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
  const _TenFootNavigation({
    required this.page,
    required this.nodes,
    required this.onSelected,
  });

  final String page;
  final Map<String, FocusNode> nodes;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => Container(
    width: 104,
    padding: const EdgeInsets.fromLTRB(10, 14, 9, 10),
    decoration: const BoxDecoration(
      color: Color(0xf5090a12),
      border: Border(right: BorderSide(color: Color(0x18ffffff))),
    ),
    child: Column(
      children: [
        const Padding(padding: EdgeInsets.only(left: 4), child: _Wordmark()),
        const SizedBox(height: 16),
        for (final item in _railPages)
          _TenFootNavItem(
            label: item.$2,
            icon: item.$3,
            selected: page == item.$1,
            focusNode: nodes[item.$1],
            onTap: () => onSelected(item.$1),
          ),
        const Spacer(),
        _TenFootNavItem(
          label: 'Settings',
          icon: Icons.settings_rounded,
          selected: page == _pageSettings,
          focusNode: nodes[_pageSettings],
          onTap: () => onSelected(_pageSettings),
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
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: _Pressable(
      onPressed: onTap,
      focusNode: focusNode,
      builder: (context, focused) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0x2aff8a1a)
              : focused
              ? const Color(0x1fffffff)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 14,
              color: selected
                  ? _accentSoft
                  : focused
                  ? Colors.white
                  : const Color(0xff8f95ae),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? const Color(0xffffc57d)
                      : focused
                      ? Colors.white
                      : const Color(0xffa3a9bf),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.primary = false,
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final foreground = primary
        ? const Color(0xff111217)
        : enabled
        ? Colors.white
        : const Color(0xff6f7488);
    return _Pressable(
      onPressed: onPressed,
      focusNode: focusNode,
      radius: 15,
      builder: (context, focused) => Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: primary
              ? (focused ? _accent : Colors.white)
              : focused
              ? const Color(0x33ffffff)
              : const Color(0x14ffffff),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: primary ? Colors.transparent : const Color(0x44ffffff),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: foreground),
            const SizedBox(width: 5),
            Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                color: foreground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

const _pageBackground = BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xff151624), Color(0xff090b12), Color(0xff06070c)],
  ),
);

String _shortTime(DateTime value) {
  final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
  return '$hour:${value.minute.toString().padLeft(2, '0')} ${value.hour < 12 ? 'AM' : 'PM'}';
}

String _clock(DateTime value) {
  final local = value.toLocal();
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  return '$hour:${local.minute.toString().padLeft(2, '0')}';
}

String _relativeTime(DateTime value, DateTime now) {
  final elapsed = now.toUtc().difference(value);
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes} min ago';
  if (elapsed.inDays < 1) return '${elapsed.inHours} hr ago';
  return '${elapsed.inDays} day${elapsed.inDays == 1 ? '' : 's'} ago';
}

double _progress(ArosGuideProgramme? item, DateTime now) {
  if (item == null) return 0;
  final length = item.stop.difference(item.start).inSeconds;
  if (length <= 0) return 0;
  return (now.toUtc().difference(item.start).inSeconds / length).clamp(
    0.0,
    1.0,
  );
}

class _TenFootHome extends StatelessWidget {
  const _TenFootHome({
    required this.activity,
    required this.recent,
    required this.apps,
    required this.onNow,
    required this.firstFocus,
    required this.onOpenLive,
    required this.onOpenGuide,
    required this.onOpenApps,
    required this.onOpenMedia,
    required this.onLaunchApp,
    required this.onPlayChannel,
    required this.onResume,
    required this.now,
  });

  final String activity;
  final List<ArosRecentPlay> recent;
  final List<ArosApp> apps;
  final List<(ArosChannel, ArosGuideProgramme?)> onNow;
  final FocusNode firstFocus;
  final VoidCallback onOpenLive;
  final VoidCallback onOpenGuide;
  final VoidCallback onOpenApps;
  final VoidCallback onOpenMedia;
  final ValueChanged<ArosApp> onLaunchApp;
  final void Function(ArosChannel channel, ArosGuideProgramme? programme)
  onPlayChannel;
  final ValueChanged<ArosRecentPlay> onResume;
  final DateTime now;

  static const int _homeApps = 12;

  @override
  Widget build(BuildContext context) {
    final latest = recent.isEmpty ? null : recent.first;
    return DecoratedBox(
      decoration: _pageBackground,
      child: Stack(
        children: [
          const Positioned.fill(
            child: CustomPaint(painter: _HomeGlowPainter()),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 11, 17, 8),
                child: Row(
                  children: [
                    Text(
                      _shortTime(now),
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
                        style: const TextStyle(fontSize: 9, color: _muted),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 2, 17, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _hero(latest),
                      if (apps.isNotEmpty)
                        _HomeRow(
                          title: 'Apps',
                          children: [
                            for (final app in apps.take(_homeApps))
                              _AppTile(
                                app: app,
                                width: 96,
                                height: 56,
                                onPressed: () => onLaunchApp(app),
                              ),
                            if (apps.length > _homeApps)
                              _ShelfTile(
                                title: 'All apps',
                                detail: '${apps.length} apps',
                                icon: Icons.apps_rounded,
                                color: const Color(0xff7a5cff),
                                onPressed: onOpenApps,
                              ),
                          ],
                        ),
                      if (onNow.isNotEmpty)
                        _HomeRow(
                          title: 'On now',
                          children: [
                            for (final entry in onNow)
                              _OnNowTile(
                                channel: entry.$1,
                                programme: entry.$2,
                                now: now,
                                onPressed: () =>
                                    onPlayChannel(entry.$1, entry.$2),
                              ),
                          ],
                        ),
                      _HomeRow(
                        title: 'My Media',
                        children: [
                          _ShelfTile(
                            title: 'My Media',
                            detail: 'Videos on this computer',
                            icon: Icons.folder_rounded,
                            color: const Color(0xff46d7a1),
                            onPressed: onOpenMedia,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hero(ArosRecentPlay? latest) => Container(
    width: double.infinity,
    height: 126,
    padding: const EdgeInsets.fromLTRB(18, 10, 14, 10),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(9),
      border: Border.all(color: const Color(0x2affffff)),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xd92b3544), Color(0xcc17212b), Color(0xee090b10)],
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
          width: 170,
          child: CustomPaint(painter: _HeroPainter()),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 300,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  latest == null ? 'LIVE TV' : 'CONTINUE WATCHING',
                  style: const TextStyle(
                    color: _accentSoft,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  latest?.name ?? 'Watch live TV',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    height: 1.05,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -.35,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  latest == null
                      ? 'Antenna and internet channels together in one guide.'
                      : '${latest.sourceName} · ${_relativeTime(latest.playedAt, now)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 9,
                    height: 1.3,
                    color: Color(0xffc2c6d3),
                  ),
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    _PillButton(
                      label: latest == null ? 'Watch live TV' : 'Resume',
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      focusNode: firstFocus,
                      onPressed: latest == null
                          ? onOpenLive
                          : () => onResume(latest),
                    ),
                    const SizedBox(width: 7),
                    _PillButton(
                      label: 'Guide',
                      icon: Icons.view_list_rounded,
                      onPressed: onOpenGuide,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// A titled shelf whose tiles scroll sideways as focus moves along it.
class _HomeRow extends StatelessWidget {
  const _HomeRow({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 5),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final child in children)
                Padding(padding: const EdgeInsets.only(right: 7), child: child),
            ],
          ),
        ),
      ],
    ),
  );
}

class _AppTile extends StatelessWidget {
  const _AppTile({
    required this.app,
    required this.width,
    required this.height,
    required this.onPressed,
    this.showTagline = false,
  });

  final ArosApp app;
  final double width;
  final double height;
  final VoidCallback onPressed;
  final bool showTagline;

  @override
  Widget build(BuildContext context) {
    final colour = Color(app.colour);
    final foreground = colour.computeLuminance() > .55
        ? const Color(0xff111217)
        : Colors.white;
    final letter = Text(
      app.initial,
      style: TextStyle(
        fontSize: 18,
        height: 1.1,
        fontWeight: FontWeight.w900,
        color: foreground,
      ),
    );
    final svg = app.logoSvg;
    return _Pressable(
      onPressed: onPressed,
      builder: (context, focused) => Container(
        width: width,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [colour, Color.lerp(colour, Colors.black, .4)!],
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              height: 22,
              child: Center(
                child: svg == null
                    ? letter
                    : SvgPicture.string(
                        svg,
                        width: 20,
                        height: 20,
                        colorFilter: ColorFilter.mode(
                          foreground,
                          BlendMode.srcIn,
                        ),
                        placeholderBuilder: (_) => letter,
                        errorBuilder: (_, _, _) => letter,
                      ),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              app.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                color: foreground,
              ),
            ),
            if (showTagline && app.tagline.isNotEmpty)
              Text(
                app.tagline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 7.5,
                  color: foreground.withValues(alpha: .8),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ShelfTile extends StatelessWidget {
  const _ShelfTile({
    required this.title,
    required this.detail,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  final String title;
  final String detail;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _Pressable(
    onPressed: onPressed,
    builder: (context, focused) => Container(
      width: 150,
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withValues(alpha: .34), const Color(0xff11131a)],
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 19, color: color),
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
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 7.5, color: _muted),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _OnNowTile extends StatelessWidget {
  const _OnNowTile({
    required this.channel,
    required this.programme,
    required this.now,
    required this.onPressed,
  });

  final ArosChannel channel;
  final ArosGuideProgramme? programme;
  final DateTime now;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final item = programme;
    return _Pressable(
      onPressed: onPressed,
      builder: (context, focused) => Container(
        width: 132,
        height: 56,
        padding: const EdgeInsets.fromLTRB(9, 6, 9, 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xff3a2630), Color(0xff14161f)],
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 7.5,
                fontWeight: FontWeight.w700,
                color: _accentSoft,
              ),
            ),
            const SizedBox(height: 1),
            Expanded(
              child: Text(
                item?.title ?? 'Live now',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (item != null) ...[
              Text(
                'Until ${_clock(item.stop)}',
                maxLines: 1,
                style: const TextStyle(fontSize: 7.5, color: _muted),
              ),
              const SizedBox(height: 3),
              LinearProgressIndicator(
                value: _progress(item, now),
                minHeight: 2,
                backgroundColor: const Color(0x33ffffff),
                color: _accent,
              ),
            ],
          ],
        ),
      ),
    );
  }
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
    canvas.save();
    canvas.clipRect(Offset.zero & size);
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
    canvas.restore();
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
      14,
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

/// Title block shared by the simple pages.
class _PageTitle extends StatelessWidget {
  const _PageTitle({required this.title, required this.icon, this.detail = ''});

  final String title;
  final IconData icon;
  final String detail;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 17, color: _accent),
      const SizedBox(width: 7),
      Text(
        title,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          detail,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 9, color: Color(0xffffba69)),
        ),
      ),
    ],
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.headline,
    required this.detail,
    this.actions = const <Widget>[],
  });

  final IconData icon;
  final String headline;
  final String detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 34, color: const Color(0xff5d6380)),
          const SizedBox(height: 8),
          Text(
            headline,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 9.5, color: _muted),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (index, action) in actions.indexed) ...[
                  if (index > 0) const SizedBox(width: 7),
                  action,
                ],
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

class _SimplePage extends StatelessWidget {
  const _SimplePage({required this.header, required this.child});

  final Widget header;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: _pageBackground,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 17, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 10),
          Expanded(child: child),
        ],
      ),
    ),
  );
}

class _ComingSoonPage extends StatelessWidget {
  const _ComingSoonPage({
    required this.title,
    required this.icon,
    required this.headline,
    required this.detail,
    required this.onOpenApps,
    required this.onOpenMedia,
  });

  final String title;
  final IconData icon;
  final String headline;
  final String detail;
  final VoidCallback onOpenApps;
  final VoidCallback onOpenMedia;

  @override
  Widget build(BuildContext context) => _SimplePage(
    header: _PageTitle(title: title, icon: icon),
    child: _EmptyState(
      icon: icon,
      headline: headline,
      detail: detail,
      actions: [
        _PillButton(
          label: 'Apps',
          icon: Icons.apps_rounded,
          onPressed: onOpenApps,
        ),
        _PillButton(
          label: 'My Media',
          icon: Icons.folder_rounded,
          onPressed: onOpenMedia,
        ),
      ],
    ),
  );
}

class _AppsPage extends StatelessWidget {
  const _AppsPage({
    required this.apps,
    required this.loaded,
    required this.notice,
    required this.onLaunch,
  });

  final List<ArosApp> apps;
  final bool loaded;
  final String notice;
  final ValueChanged<ArosApp> onLaunch;

  @override
  Widget build(BuildContext context) => _SimplePage(
    header: _PageTitle(title: 'Apps', icon: Icons.apps_rounded, detail: notice),
    child: apps.isEmpty
        ? _EmptyState(
            icon: Icons.apps_rounded,
            headline: loaded ? 'No apps yet' : 'Looking for apps…',
            detail: loaded ? 'Apps you can open will show up here.' : '',
          )
        : SingleChildScrollView(
            padding: const EdgeInsets.all(2),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final app in apps)
                  _AppTile(
                    app: app,
                    width: 118,
                    height: 72,
                    showTagline: true,
                    onPressed: () => onLaunch(app),
                  ),
              ],
            ),
          ),
  );
}

class _MyMediaPage extends StatelessWidget {
  const _MyMediaPage({required this.onPlaySample});

  final VoidCallback onPlaySample;

  @override
  Widget build(BuildContext context) => _SimplePage(
    header: const _PageTitle(title: 'My Media', icon: Icons.folder_rounded),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Your own videos are not listed here yet. '
          'For now you can play the sample video that came with the player.',
          style: TextStyle(fontSize: 9.5, color: _muted),
        ),
        const SizedBox(height: 12),
        _ShelfTile(
          title: 'Sample video',
          detail: 'Play it now',
          icon: Icons.play_circle_fill_rounded,
          color: const Color(0xff46d7a1),
          onPressed: onPlaySample,
        ),
      ],
    ),
  );
}

class _ArosSettingsPage extends StatefulWidget {
  const _ArosSettingsPage({required this.videoRepository});

  final ArosVideoRepository videoRepository;

  @override
  State<_ArosSettingsPage> createState() => _ArosSettingsPageState();
}

class _ArosSettingsPageState extends State<_ArosSettingsPage> {
  String _selected = 'automatic';
  String _active = '';
  String _renderer = '';
  String _notice = '';
  String _decodeMode = 'automatic';
  String _decodeThreads = '0';
  String _activeDecoder = '';
  String _decodeNotice = '';
  ArosVideoRender _render = ArosVideoRender.gpu;
  String _renderActive = '';
  String _renderNotice = '';

  @override
  void initState() {
    super.initState();
    _request('get');
    _decodeRequest('get');
    _renderRequest(null);
  }

  Future<void> _renderRequest(ArosVideoRender? change) async {
    final reply = change == null
        ? await widget.videoRepository.query()
        : await widget.videoRepository.setRender(change);
    if (!mounted) return;
    setState(() {
      if (reply != null) {
        _render = reply.render;
        _renderActive = reply.active;
      }
      if (change != null) {
        _renderNotice = reply == null
            ? 'This setting is not available right now.'
            : reply.saved == true
            ? 'Saved.'
            : 'This setting could not be saved.';
      }
    });
  }

  Future<Map<String, String>?> _send(String channel, String command) async {
    final response = await ServicesBinding.instance.defaultBinaryMessenger.send(
      channel,
      ByteData.sublistView(Uint8List.fromList(utf8.encode(command))),
    );
    if (response == null) return null;
    return parseArosKeyValues(
      utf8.decode(
        response.buffer.asUint8List(
          response.offsetInBytes,
          response.lengthInBytes,
        ),
        allowMalformed: true,
      ),
    );
  }

  Future<void> _decodeRequest(String command) async {
    final values = await _send('vysetv/decoding', command);
    if (!mounted || values == null) return;
    setState(() {
      _decodeMode = values['mode'] ?? _decodeMode;
      _decodeThreads = values['threads'] ?? _decodeThreads;
      _activeDecoder = values['active'] ?? _activeDecoder;
      if (command.startsWith('set-')) {
        _decodeNotice = values['saved'] == '1'
            ? 'Saved. This applies to the next thing you play.'
            : 'This setting could not be saved.';
      }
    });
  }

  Future<void> _request(String command) async {
    final values = await _send('vysetv/graphics', command);
    if (!mounted || values == null) return;
    setState(() {
      _selected = values['selected'] ?? _selected;
      _active = values['active'] ?? _active;
      _renderer = values['renderer'] ?? _renderer;
      if (command.startsWith('set:')) {
        _notice = values['saved'] == '1'
            ? 'Saved. Close and reopen the player to use it.'
            : 'This setting could not be saved.';
      }
    });
  }

  /// Turns a native device word into the words used on this page.
  static String? _plainDevice(String value) {
    final text = value.toLowerCase();
    if (text.contains('soft') || text.contains('cpu')) return 'the processor';
    if (text.contains('hard') ||
        text.contains('gpu') ||
        text.contains('opengl') ||
        text.contains('vaapi') ||
        text.contains('va-api')) {
      return 'the graphics card';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final playingWith = _renderActive == 'gpu'
        ? 'Playing now with the graphics card. '
        : _renderActive == 'cpu'
        ? 'Playing now with the processor. '
        : '';
    final decoder = _plainDevice(_activeDecoder);
    final menus = _plainDevice(_active);
    return _SimplePage(
      header: const _PageTitle(title: 'Settings', icon: Icons.settings_rounded),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(right: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SettingsGroup('Video'),
            _SettingsLabel(
              'Draw video with',
              '${playingWith}Changes apply to the next thing you play.',
            ),
            _SettingsChoice(
              title: 'Graphics card',
              detail: 'Smoothest picture. Best for most computers.',
              selected: _render == ArosVideoRender.gpu,
              onTap: () => _renderRequest(ArosVideoRender.gpu),
            ),
            _SettingsChoice(
              title: 'Processor',
              detail: 'Try this if the picture looks wrong or stays black.',
              selected: _render == ArosVideoRender.cpu,
              onTap: () => _renderRequest(ArosVideoRender.cpu),
            ),
            _SettingsNotice(_renderNotice),
            _SettingsLabel(
              'Decode video with',
              decoder == null ? '' : 'Now using $decoder.',
            ),
            _SettingsChoice(
              title: 'Automatic',
              detail: 'Uses the graphics card when it can, otherwise the processor.',
              selected: _decodeMode == 'automatic',
              onTap: () => _decodeRequest('set-mode:automatic'),
            ),
            _SettingsChoice(
              title: 'Graphics card',
              detail: 'Always try the graphics card first.',
              selected: _decodeMode == 'hardware',
              onTap: () => _decodeRequest('set-mode:hardware'),
            ),
            _SettingsChoice(
              title: 'Processor',
              detail: 'Never use the graphics card to decode video.',
              selected: _decodeMode == 'software',
              onTap: () => _decodeRequest('set-mode:software'),
            ),
            const _SettingsLabel('Processor cores for video', ''),
            _SettingsChoice(
              title: 'All cores',
              detail: 'Fastest. Best for HD video.',
              selected: _decodeThreads == '0',
              onTap: () => _decodeRequest('set-threads:0'),
            ),
            _SettingsChoice(
              title: 'One core',
              detail: 'Slower. Only useful when tracking down a problem.',
              selected: _decodeThreads == '1',
              onTap: () => _decodeRequest('set-threads:1'),
            ),
            _SettingsNotice(_decodeNotice),
            const SizedBox(height: 6),
            const _SettingsGroup('Menus'),
            _SettingsLabel(
              'Draw menus with',
              menus == null
                  ? ''
                  : 'Now using $menus${_renderer.isEmpty ? '' : ' ($_renderer)'}.',
            ),
            _SettingsChoice(
              title: 'Automatic',
              detail: 'Uses the graphics card when it works.',
              selected: _selected == 'automatic',
              onTap: () => _request('set:automatic'),
            ),
            _SettingsChoice(
              title: 'Graphics card',
              detail: 'Always use the graphics card.',
              selected: _selected == 'opengl',
              onTap: () => _request('set:opengl'),
            ),
            _SettingsChoice(
              title: 'Processor',
              detail: 'Works on every computer, but menus may feel slower.',
              selected: _selected == 'software',
              onTap: () => _request('set:software'),
            ),
            _SettingsNotice(_notice),
          ],
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text(
      title.toUpperCase(),
      style: const TextStyle(
        fontSize: 9,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.2,
        color: _accentSoft,
      ),
    ),
  );
}

class _SettingsLabel extends StatelessWidget {
  const _SettingsLabel(this.title, this.detail);

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
        ),
        if (detail.isNotEmpty)
          Text(detail, style: const TextStyle(fontSize: 9, color: _muted)),
      ],
    ),
  );
}

class _SettingsNotice extends StatelessWidget {
  const _SettingsNotice(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => text.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 6),
          child: Text(
            text,
            style: const TextStyle(fontSize: 9.5, color: Color(0xffffba69)),
          ),
        );
}

class _SettingsChoice extends StatelessWidget {
  const _SettingsChoice({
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
    padding: const EdgeInsets.only(bottom: 5),
    child: _Pressable(
      onPressed: onTap,
      radius: 6,
      builder: (context, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: focused
              ? const Color(0xff23283d)
              : selected
              ? const Color(0xff191d2f)
              : const Color(0xff121526),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 15,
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
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    detail,
                    style: const TextStyle(
                      fontSize: 8.5,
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
  final _idleFocus = FocusNode(debugLabel: 'player picture');
  final _fullscreenFocus = FocusNode(debugLabel: 'player full screen');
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
      if (!mounted) return;
      setState(() => _bannerVisible = false);
      _idleFocus.requestFocus();
    });
  }

  void _showBanner() {
    final wasHidden = !_bannerVisible;
    setState(() => _bannerVisible = true);
    _restartBannerTimer();
    if (wasHidden) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _bannerVisible) _fullscreenFocus.requestFocus();
      });
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _isBackKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    if (!_bannerVisible) {
      // The first press only brings the controls back.
      _showBanner();
      return KeyEventResult.handled;
    }
    _restartBannerTimer();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _idleFocus.dispose();
    _fullscreenFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentTime = widget.now ?? DateTime.now();
    final item = widget.programme;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleKey,
      child: GestureDetector(
        onTap: _showBanner,
        behavior: HitTestBehavior.opaque,
        onDoubleTap: widget.onFullscreen,
        child: Stack(
          children: [
            Positioned.fill(
              child: Focus(
                focusNode: _idleFocus,
                skipTraversal: true,
                child: const ColoredBox(
                  color: Colors.black,
                  child: Texture(textureId: 1, freeze: false),
                ),
              ),
            ),
            Positioned(
              left: 12,
              top: 10,
              right: 12,
              child: IgnorePointer(
                ignoring: !_bannerVisible,
                child: ExcludeFocus(
                  excluding: !_bannerVisible,
                  child: AnimatedOpacity(
                    opacity: _bannerVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 260),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xaa000000),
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
                                    fontSize: 7.5,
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
                                      fontSize: 7.5,
                                      color: Color(0xffaeb2c0),
                                    ),
                                  ),
                                if (item != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: LinearProgressIndicator(
                                      value: _progress(item, currentTime),
                                      minHeight: 2,
                                      backgroundColor: const Color(0x44ffffff),
                                      color: _accent,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _PillButton(
                            label: widget.fullscreen
                                ? 'Exit full screen'
                                : 'Full screen',
                            icon: widget.fullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            focusNode: _fullscreenFocus,
                            onPressed: widget.onFullscreen,
                          ),
                          const SizedBox(width: 6),
                          _PillButton(
                            label: 'Back',
                            icon: Icons.arrow_back_rounded,
                            onPressed: widget.onBack,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live TV (a channel list) and Guide (a timeline grid) over one lineup.
class _ArosLiveTvPage extends StatefulWidget {
  const _ArosLiveTvPage({
    required this.controller,
    required this.guideMode,
    required this.listFocus,
    required this.onPlay,
    this.previewNow,
  });

  final ArosLiveTvController controller;
  final bool guideMode;

  /// Where focus lands first: the channel list, or the first button while
  /// there are no channels yet.
  final FocusNode listFocus;
  final void Function(
    ArosChannel channel,
    String sourceName,
    ArosGuideProgramme? programme,
  )
  onPlay;
  final DateTime? previewNow;

  @override
  State<_ArosLiveTvPage> createState() => _ArosLiveTvPageState();
}

class _ArosLiveTvPageState extends State<_ArosLiveTvPage> {
  final _scroll = ScrollController();
  ArosLiveTvSnapshot? _seen;
  ArosChannel? _selected;
  String _group = 'All';
  String _query = '';
  bool _listFocused = false;
  late DateTime _windowStart;

  ArosLiveTvController get _live => widget.controller;
  DateTime get _now => widget.previewNow ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _windowStart = _floorHalfHour(_now);
    _seen = _live.snapshot;
    _selected = _seen?.channels.firstOrNull;
    _live.addListener(_onLiveChanged);
    if (_seen == null) {
      // Let this page reach the screen before any file or network work.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _live.restore();
      });
    }
  }

  @override
  void dispose() {
    _live.removeListener(_onLiveChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onLiveChanged() {
    if (!mounted) return;
    final snapshot = _live.snapshot;
    final changed = !identical(snapshot, _seen);
    final hadFocus = changed && FocusScope.of(context).hasFocus;
    setState(() {
      if (changed) {
        _seen = snapshot;
        _selected = snapshot?.channels.firstOrNull;
        _group = 'All';
      }
    });
    if (hadFocus) _focusListSoon();
  }

  void _focusListSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = widget.listFocus;
      if (mounted && node.context != null && node.canRequestFocus) {
        node.requestFocus();
      }
    });
  }

  Future<void> _addChannels() async {
    final source = await showDialog<ArosPlaylistSource>(
      context: context,
      builder: (context) => _AddChannelsDialog(current: _live.snapshot?.source),
    );
    if (source != null && mounted && await _live.load(source)) {
      _focusListSoon();
    }
  }

  Future<void> _findAntenna() async {
    final devices = await _live.findTuners();
    if (!mounted || devices.isEmpty) return;
    var selected = devices.first;
    if (devices.length > 1) {
      final choice = await showDialog<ArosHdhomerunDevice>(
        context: context,
        builder: (context) => _DialogKeys(
          child: SimpleDialog(
            backgroundColor: const Color(0xff111424),
            title: const Text(
              'Choose your tuner',
              style: TextStyle(fontSize: 15),
            ),
            contentPadding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            children: [
              for (final device in devices)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _Pressable(
                    onPressed: () => Navigator.pop(context, device),
                    builder: (context, focused) => Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: focused
                            ? const Color(0xff23283d)
                            : const Color(0xff171a2b),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        '${device.name} ${device.deviceId}  ·  '
                        '${device.tunerCount} tuners',
                        style: const TextStyle(fontSize: 10),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      if (choice == null || !mounted) return;
      selected = choice;
    }
    if (await _live.load(selected.asSource())) _focusListSoon();
  }

  String _sourceName(ArosChannel channel) => channel.sourceName.isEmpty
      ? _live.snapshot?.source.name ?? 'Live TV'
      : channel.sourceName;

  void _play(ArosChannel channel) =>
      widget.onPlay(channel, _sourceName(channel), _programmeFor(channel));

  List<ArosChannel> _visibleChannels() {
    final snapshot = _live.snapshot;
    if (snapshot == null) return const <ArosChannel>[];
    final query = _query.trim().toLowerCase();
    return snapshot.channels
        .where(
          (item) =>
              (_group == 'All' || item.group == _group) &&
              (query.isEmpty ||
                  item.name.toLowerCase().contains(query) ||
                  item.group.toLowerCase().contains(query)),
        )
        .toList();
  }

  double get _rowExtent => widget.guideMode
      ? _ProgrammeGuideGrid._rowHeight
      : _ChannelList._rowHeight;

  void _reveal(int index) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final top = index * _rowExtent;
    var target = position.pixels;
    if (top < target) {
      target = top;
    } else if (top + _rowExtent > target + position.viewportDimension) {
      target = top + _rowExtent - position.viewportDimension;
    }
    target = target.clamp(0.0, position.maxScrollExtent);
    if (target != position.pixels) _scroll.jumpTo(target);
  }

  /// Moves the highlighted channel; false at either end of the list.
  bool _selectOffset(List<ArosChannel> visible, int offset) {
    if (visible.isEmpty) return false;
    final current = _selected == null ? -1 : visible.indexOf(_selected!);
    final next = current < 0 ? 0 : current + offset;
    if (next < 0 || next >= visible.length) return false;
    setState(() => _selected = visible[next]);
    _reveal(next);
    return true;
  }

  KeyEventResult _handleListKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final visible = _visibleChannels();
    if (key == LogicalKeyboardKey.arrowDown) {
      // Stay on the list at its end rather than jumping somewhere else.
      _selectOffset(visible, 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      return _selectOffset(visible, -1)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (widget.guideMode && key == LogicalKeyboardKey.arrowRight) {
      setState(
        () => _windowStart = _windowStart.add(const Duration(minutes: 30)),
      );
      return KeyEventResult.handled;
    }
    if (widget.guideMode && key == LogicalKeyboardKey.arrowLeft) {
      // Left walks back to the present, then on to the menu.
      if (!_windowStart.isAfter(_floorHalfHour(_now))) {
        return KeyEventResult.ignored;
      }
      setState(
        () => _windowStart = _windowStart.subtract(const Duration(minutes: 30)),
      );
      return KeyEventResult.handled;
    }
    if (_isSelectKey(key)) {
      final selected = _selected;
      if (event is KeyDownEvent && selected != null) _play(selected);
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

  ArosGuideProgramme? _programmeFor(ArosChannel channel) {
    final schedule = _live.snapshot?.guide.scheduleFor(channel) ?? const [];
    final instant = _now.toUtc();
    return schedule.where((item) => item.isOnAt(instant)).firstOrNull ??
        schedule.firstOrNull;
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _tapChannel(ArosChannel channel) {
    widget.listFocus.requestFocus();
    setState(() => _selected = channel);
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _live.snapshot;
    final loading = _live.loading;
    final guideNow = _now;
    final selected = _selected;
    final visible = _visibleChannels();
    final groups = <String>['All'];
    if (snapshot != null) {
      groups.addAll(
        snapshot.channels.map((item) => item.group).toSet()..remove(''),
      );
    }

    return DecoratedBox(
      decoration: _pageBackground,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 28,
              child: Row(
                children: [
                  Icon(
                    widget.guideMode
                        ? Icons.view_list_rounded
                        : Icons.live_tv_rounded,
                    size: 17,
                    color: _accent,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    widget.guideMode ? 'Guide' : 'Live TV',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  const SizedBox(width: 8),
                  if (snapshot != null)
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        reverse: true,
                        child: Row(
                          children: [
                            SizedBox(
                              width: 104,
                              height: 28,
                              child: TextField(
                                onChanged: (value) =>
                                    setState(() => _query = value),
                                style: const TextStyle(fontSize: 9),
                                decoration: InputDecoration(
                                  hintText: 'Find a channel',
                                  hintStyle: const TextStyle(
                                    fontSize: 9,
                                    color: Color(0xff777d91),
                                  ),
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 13,
                                  ),
                                  prefixIconConstraints: const BoxConstraints(
                                    minWidth: 26,
                                  ),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  filled: true,
                                  fillColor: const Color(0x66181a22),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide.none,
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: const BorderSide(
                                      color: Colors.white,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            _PillButton(
                              label: 'Antenna',
                              icon: Icons.settings_input_antenna_rounded,
                              onPressed: loading ? null : _findAntenna,
                            ),
                            const SizedBox(width: 5),
                            _PillButton(
                              label: 'Add channels',
                              icon: Icons.add_rounded,
                              onPressed: loading ? null : _addChannels,
                            ),
                            const SizedBox(width: 5),
                            _PillButton(
                              label: 'Refresh',
                              icon: Icons.refresh_rounded,
                              onPressed: loading
                                  ? null
                                  : () => _live.load(snapshot.source),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            if (snapshot == null)
              Expanded(
                child: _EmptyState(
                  icon: Icons.live_tv_rounded,
                  headline: 'No channels yet',
                  detail: _live.status,
                  actions: [
                    _PillButton(
                      label: 'Antenna',
                      icon: Icons.settings_input_antenna_rounded,
                      focusNode: widget.listFocus,
                      onPressed: loading ? null : _findAntenna,
                    ),
                    _PillButton(
                      label: 'Add channels',
                      icon: Icons.add_rounded,
                      onPressed: loading ? null : _addChannels,
                    ),
                  ],
                ),
              )
            else ...[
              _GuidePreview(
                channel: selected,
                programme: selected == null ? null : _programmeFor(selected),
                sourceName: selected == null ? '' : _sourceName(selected),
                now: guideNow,
                onPlay: selected == null ? null : () => _play(selected),
              ),
              if (widget.guideMode) ...[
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
                                    : DateTime(
                                        day.year,
                                        day.month,
                                        day.day,
                                        12,
                                      );
                              });
                            },
                          ),
                        ),
                        if (offset < 4) const SizedBox(width: 3),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              SizedBox(
                height: 24,
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final group in groups)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: _GroupChip(
                                  label: group,
                                  selected: _group == group,
                                  onPressed: () => setState(() {
                                    _group = group;
                                    final matches = snapshot.channels.where(
                                      (item) =>
                                          group == 'All' || item.group == group,
                                    );
                                    if (matches.isNotEmpty) {
                                      _selected = matches.first;
                                    }
                                    if (_scroll.hasClients) _scroll.jumpTo(0);
                                  }),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 250),
                      child: Text(
                        _live.status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 8.5, color: _muted),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: Focus(
                  focusNode: widget.listFocus,
                  canRequestFocus: visible.isNotEmpty,
                  onFocusChange: (value) =>
                      setState(() => _listFocused = value),
                  onKeyEvent: (_, event) => _handleListKey(event),
                  child: widget.guideMode
                      ? _ProgrammeGuideGrid(
                          channels: visible,
                          guide: snapshot.guide,
                          windowStart: _windowStart,
                          now: guideNow,
                          selected: selected,
                          focused: _listFocused,
                          scroll: _scroll,
                          onSelected: _tapChannel,
                          onPlay: _play,
                        )
                      : _ChannelList(
                          channels: visible,
                          guide: snapshot.guide,
                          now: guideNow,
                          selected: selected,
                          focused: _listFocused,
                          scroll: _scroll,
                          onSelected: _tapChannel,
                          onPlay: _play,
                        ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AddChannelsDialog extends StatefulWidget {
  const _AddChannelsDialog({required this.current});

  final ArosPlaylistSource? current;

  @override
  State<_AddChannelsDialog> createState() => _AddChannelsDialogState();
}

class _AddChannelsDialogState extends State<_AddChannelsDialog> {
  late final _name = TextEditingController(
    text: widget.current?.name ?? 'My channels',
  );
  late final _playlist = TextEditingController(
    text: widget.current?.playlistAddress ?? '',
  );
  late final _guide = TextEditingController(
    text: widget.current?.guideAddress ?? '',
  );

  @override
  void dispose() {
    _name.dispose();
    _playlist.dispose();
    _guide.dispose();
    super.dispose();
  }

  void _submit() {
    if (_playlist.text.trim().isEmpty) return;
    final current = widget.current;
    final sameList =
        current != null && current.playlistAddress == _playlist.text.trim();
    Navigator.pop(
      context,
      ArosPlaylistSource(
        name: _name.text.trim().isEmpty ? 'My channels' : _name.text.trim(),
        playlistAddress: _playlist.text.trim(),
        guideAddress: _guide.text.trim(),
        kind: sameList ? current.kind : 'm3u',
        deviceAuth: sameList ? current.deviceAuth : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _DialogKeys(
    child: AlertDialog(
      backgroundColor: const Color(0xff111424),
      title: const Text('Add channels', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 4),
              _SourceField(
                controller: _playlist,
                label: 'Channel list address',
                autofocus: true,
              ),
              const SizedBox(height: 8),
              _SourceField(
                controller: _guide,
                label: 'Guide address (optional)',
              ),
              const SizedBox(height: 8),
              _SourceField(controller: _name, label: 'Name'),
              const SizedBox(height: 8),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Use the address your TV provider gave you, or a file '
                  'on this computer.\n'
                  'For example http://server/channels.m3u or '
                  'Work:TV/channels.m3u',
                  style: TextStyle(fontSize: 8.5, color: _muted),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        _PillButton(
          label: 'Cancel',
          icon: Icons.close_rounded,
          onPressed: () => Navigator.pop(context),
        ),
        _PillButton(
          label: 'Add',
          icon: Icons.check_rounded,
          primary: true,
          onPressed: _submit,
        ),
      ],
    ),
  );
}

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _Pressable(
    onPressed: onPressed,
    radius: 12,
    builder: (context, focused) => Container(
      height: 24,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        color: selected
            ? const Color(0xff7a5cff)
            : focused
            ? const Color(0x33ffffff)
            : const Color(0x14ffffff),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w700),
      ),
    ),
  );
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
              width: 62,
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
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    item == null
                        ? 'No programme information'
                        : '${item.title}  ·  ${_clock(item.start)}–${_clock(item.stop)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 8.5,
                      color: Color(0xffc4c7d2),
                    ),
                  ),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: _progress(item, now),
                    minHeight: 2,
                    backgroundColor: const Color(0x33ffffff),
                    color: _accent,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 9),
            if (sourceName.isNotEmpty)
              Container(
                constraints: const BoxConstraints(maxWidth: 104),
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
                    fontSize: 7.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            const SizedBox(width: 7),
            _PillButton(
              label: 'Watch',
              icon: Icons.play_arrow_rounded,
              primary: true,
              onPressed: onPlay,
            ),
            const SizedBox(width: 9),
          ],
        ),
      ),
    );
  }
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
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  @override
  Widget build(BuildContext context) => _Pressable(
    onPressed: onTap,
    radius: 5,
    builder: (context, focused) => Container(
      decoration: BoxDecoration(
        color: selected
            ? const Color(0x2aff8a1a)
            : focused
            ? const Color(0x33ffffff)
            : const Color(0x3d171922),
        border: Border(
          bottom: BorderSide(
            color: selected ? _accent : Colors.transparent,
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
              fontSize: 7.5,
              height: 1.1,
              fontWeight: FontWeight.w700,
              color: selected
                  ? const Color(0xffffab52)
                  : const Color(0xff9297aa),
            ),
          ),
          Text(
            '${date.month}/${date.day}',
            style: const TextStyle(
              fontSize: 8,
              height: 1.1,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    ),
  );
}

/// The channel number and name cell shared by the list and the grid.
class _ChannelCell extends StatelessWidget {
  const _ChannelCell({required this.channel});

  final ArosChannel channel;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 27,
        height: 25,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xff242731),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          channel.id.isEmpty ? 'TV' : channel.id,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.fade,
          style: const TextStyle(fontSize: 7.5, fontWeight: FontWeight.w900),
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
                fontSize: 8.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (channel.group.isNotEmpty)
              Text(
                channel.group,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 7.5, color: Color(0xff8e94a6)),
              ),
          ],
        ),
      ),
    ],
  );
}

BoxDecoration _rowRing(bool visible) => BoxDecoration(
  border: Border.all(
    color: visible ? Colors.white : Colors.transparent,
    width: 2,
  ),
);

const _noChannelsFound = Center(
  child: Text(
    'No channels found',
    style: TextStyle(fontSize: 9.5, color: Color(0xff8d92a5)),
  ),
);

/// Live TV: one line per channel with what is on now and next.
class _ChannelList extends StatelessWidget {
  const _ChannelList({
    required this.channels,
    required this.guide,
    required this.now,
    required this.selected,
    required this.focused,
    required this.scroll,
    required this.onSelected,
    required this.onPlay,
  });

  final List<ArosChannel> channels;
  final ArosGuide guide;
  final DateTime now;
  final ArosChannel? selected;
  final bool focused;
  final ScrollController scroll;
  final ValueChanged<ArosChannel> onSelected;
  final ValueChanged<ArosChannel> onPlay;

  static const double _rowHeight = 42;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xb8090a0f),
        border: Border.all(color: const Color(0x22ffffff)),
      ),
      child: channels.isEmpty
          ? _noChannelsFound
          : ExcludeFocus(
              child: ListView.builder(
                controller: scroll,
                itemCount: channels.length,
                itemExtent: _rowHeight,
                itemBuilder: (context, index) {
                  final channel = channels[index];
                  final isSelected = identical(channel, selected);
                  final schedule = guide.scheduleFor(channel);
                  final instant = now.toUtc();
                  final current = schedule
                      .where((item) => item.isOnAt(instant))
                      .firstOrNull;
                  final next = schedule
                      .where((item) => item.start.isAfter(instant))
                      .firstOrNull;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelected(channel),
                    onDoubleTap: () => onPlay(channel),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundDecoration: _rowRing(isSelected && focused),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? const Color(0x36ff8a1a)
                            : Colors.transparent,
                        border: const Border(
                          top: BorderSide(color: Color(0x18ffffff)),
                        ),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 150,
                            child: _ChannelCell(channel: channel),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  current?.title ?? 'No guide information',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w800,
                                    color: current == null
                                        ? const Color(0xff7b8092)
                                        : null,
                                  ),
                                ),
                                if (current != null) ...[
                                  const SizedBox(height: 3),
                                  LinearProgressIndicator(
                                    value: _progress(current, now),
                                    minHeight: 2,
                                    backgroundColor: const Color(0x33ffffff),
                                    color: _accent,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 150,
                            child: Text(
                              next == null
                                  ? ''
                                  : '${_clock(next.start)}  ${next.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 8.5,
                                color: _muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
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
    required this.focused,
    required this.scroll,
    required this.onSelected,
    required this.onPlay,
  });

  final List<ArosChannel> channels;
  final ArosGuide guide;
  final DateTime windowStart;
  final DateTime now;
  final ArosChannel? selected;
  final bool focused;
  final ScrollController scroll;
  final ValueChanged<ArosChannel> onSelected;
  final ValueChanged<ArosChannel> onPlay;

  static const double _channelWidth = 132;
  static const double _headerHeight = 24;
  static const double _rowHeight = 44;
  static const int _slotCount = 3;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final programmeWidth = (constraints.maxWidth - _channelWidth - 2).clamp(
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
          child: Padding(
            padding: const EdgeInsets.all(1),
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
                          'Channels',
                          style: TextStyle(
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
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
                            _shortTime(
                              windowStart.add(Duration(minutes: index * 30)),
                            ),
                            style: TextStyle(
                              fontSize: 8.5,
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
                      ? _noChannelsFound
                      : ExcludeFocus(
                          child: ListView.builder(
                            controller: scroll,
                            itemCount: channels.length,
                            itemExtent: _rowHeight,
                            itemBuilder: (context, index) {
                              final channel = channels[index];
                              final isSelected = identical(channel, selected);
                              return _ProgrammeGuideRow(
                                channel: channel,
                                schedule: guide.scheduleFor(channel),
                                windowStart: windowStart,
                                now: now,
                                programmeWidth: programmeWidth,
                                selected: isSelected,
                                ringed: isSelected && focused,
                                onSelected: () => onSelected(channel),
                                onPlay: () => onPlay(channel),
                              );
                            },
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ProgrammeGuideRow extends StatelessWidget {
  const _ProgrammeGuideRow({
    required this.channel,
    required this.schedule,
    required this.windowStart,
    required this.now,
    required this.programmeWidth,
    required this.selected,
    required this.ringed,
    required this.onSelected,
    required this.onPlay,
  });

  final ArosChannel channel;
  final List<ArosGuideProgramme> schedule;
  final DateTime windowStart;
  final DateTime now;
  final double programmeWidth;
  final bool selected;
  final bool ringed;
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
    return Container(
      height: _ProgrammeGuideGrid._rowHeight,
      foregroundDecoration: _rowRing(ringed),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSelected,
            onDoubleTap: onPlay,
            child: Container(
              width: _ProgrammeGuideGrid._channelWidth,
              padding: const EdgeInsets.fromLTRB(8, 5, 5, 5),
              decoration: BoxDecoration(
                color: selected
                    ? const Color(0x36ff8a1a)
                    : const Color(0xff11131a),
                border: const Border(
                  top: BorderSide(color: Color(0x18ffffff)),
                  right: BorderSide(color: Color(0x22ffffff)),
                ),
              ),
              child: _ChannelCell(channel: channel),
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
                      behavior: HitTestBehavior.opaque,
                      onTap: onSelected,
                      onDoubleTap: onPlay,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.centerLeft,
                        child: const Text(
                          'No guide information',
                          style: TextStyle(
                            fontSize: 8.5,
                            color: Color(0xff7b8092),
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
                          vertical: 3,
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
                                fontSize: 8.5,
                                height: 1.2,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${_clock(programme.start)}–${_clock(programme.stop)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 7.5,
                                height: 1.2,
                                color: Color(0xffa5aaba),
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
}

class _SourceField extends StatelessWidget {
  const _SourceField({
    required this.controller,
    required this.label,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final String label;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    autofocus: autofocus,
    textInputAction: TextInputAction.next,
    style: const TextStyle(fontSize: 10),
    decoration: InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(fontSize: 9.5),
      isDense: true,
      border: const OutlineInputBorder(),
      enabledBorder: const OutlineInputBorder(
        borderSide: BorderSide(color: Color(0x44ffffff)),
      ),
      focusedBorder: const OutlineInputBorder(
        borderSide: BorderSide(color: Colors.white, width: 2),
      ),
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


/// The keyboard for typing into an app's page with a remote: arrows move,
/// OK presses, and the runner sends what is pressed to the page.
class _WebKeyboard extends StatefulWidget {
  const _WebKeyboard({
    required this.onText,
    required this.onKey,
    required this.onDone,
  });

  final ValueChanged<String> onText;
  final ValueChanged<String> onKey;
  final VoidCallback onDone;

  @override
  State<_WebKeyboard> createState() => _WebKeyboardState();
}

class _WebKeyboardState extends State<_WebKeyboard> {
  static const _letters = <String>[
    '1234567890',
    'qwertyuiop',
    'asdfghjkl@',
    'zxcvbnm.-_',
  ];
  static const _marks = <String>[
    r'!@#$%^&*()',
    r'-_=+[]{}<>',
    r""";:'",.?/\|""",
    r'~`      ',
  ];
  bool _capitals = false;
  bool _symbols = false;

  void _type(String text) {
    widget.onText(_capitals ? text.toUpperCase() : text);
    if (_capitals) setState(() => _capitals = false);
  }

  Widget _key(
    String label,
    VoidCallback onPressed, {
    int flex = 1,
    bool autofocus = false,
    bool lit = false,
  }) => Expanded(
    flex: flex,
    child: Padding(
      padding: const EdgeInsets.all(2),
      child: OutlinedButton(
        autofocus: autofocus,
        onPressed: onPressed,
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
          foregroundColor: const WidgetStatePropertyAll(Colors.white),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? const Color(0xFFE8872B)
                : lit
                ? const Color(0xFF4A4038)
                : const Color(0xFF26262C),
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? Colors.white
                  : const Color(0xFF3A3A42),
              width: states.contains(WidgetState.focused) ? 2 : 1,
            ),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    child: Container(
      width: double.infinity,
      color: const Color(0xF2141418),
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final row in _symbols ? _marks : _letters)
            Row(
              children: [
                for (final letter in row.split(''))
                  if (letter == ' ')
                    const Expanded(child: SizedBox())
                  else
                    _key(
                      _capitals && !_symbols ? letter.toUpperCase() : letter,
                      () => _type(letter),
                      autofocus: letter == 'q' || letter == '!',
                    ),
              ],
            ),
          Row(
            children: [
              _key(
                _symbols ? 'abc' : '!#?',
                () => setState(() => _symbols = !_symbols),
                flex: 2,
                lit: _symbols,
              ),
              _key(
                'Capitals',
                () => setState(() => _capitals = !_capitals),
                flex: 2,
                lit: _capitals,
              ),
              _key('Space', () => widget.onText(' '), flex: 3),
              _key('.com', () => widget.onText('.com'), flex: 2),
              _key('Delete', () => widget.onKey('backspace'), flex: 2),
              _key('Next', () => widget.onKey('tab'), flex: 2),
              _key('Enter', () => widget.onKey('enter'), flex: 2),
              _key('Done', widget.onDone, flex: 2),
            ],
          ),
        ],
      ),
    ),
  );
}
