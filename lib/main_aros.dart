// Native AROS entry point for the scoped VyseTV media-center port.
//
// This intentionally depends only on Flutter itself. The shared Plex,
// Jellyfin, Emby, IPTV and libmpv services are wired behind this shell as their
// AROS plugins become available; the scraper, torrent, debrid and party stacks
// from the upstream application are outside the AROS product scope.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const VyseArosApp());

class VyseArosApp extends StatelessWidget {
  const VyseArosApp({super.key});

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
    home: const _MediaHome(),
  );
}

class _MediaHome extends StatefulWidget {
  const _MediaHome();

  @override
  State<_MediaHome> createState() => _MediaHomeState();
}

class _MediaHomeState extends State<_MediaHome> {
  String _activity = 'Good evening';
  bool _playerActive = false;

  static const _amber = Color(0xffffa53a);
  static const _dim = Color(0xffa3a8c3);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Row(
      children: [
        Container(
          width: 116,
          padding: const EdgeInsets.fromLTRB(14, 18, 10, 12),
          decoration: const BoxDecoration(
            color: Color(0xff090a13),
            border: Border(right: BorderSide(color: Color(0x18ffffff))),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Wordmark(),
              SizedBox(height: 22),
              _NavItem('HOME', true),
              _NavItem('MOVIES', false),
              _NavItem('SHOWS', false),
              _NavItem('LIVE TV', false),
              _NavItem('MUSIC', false),
              _NavItem('LIBRARY', false),
              Spacer(),
              _NavItem('SETTINGS', false),
              SizedBox(height: 4),
              Text(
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
          child: Stack(
            children: [
              Positioned.fill(child: _Backdrop(playerActive: _playerActive)),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 17, 18, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          _activity,
                          style: const TextStyle(color: _dim, fontSize: 11),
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
                              _activity = 'Playing native libmpv preview';
                              _playerActive = true;
                            });
                            final Uint8List command = Uint8List.fromList(
                              utf8.encode('play-demo'),
                            );
                            ServicesBinding.instance.defaultBinaryMessenger
                                .send(
                                  'vysetv/player',
                                  ByteData.sublistView(command),
                                )
                                ?.ignore();
                            debugPrint('VyseTV AROS: continue selected');
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: _amber,
                            foregroundColor: const Color(0xff151006),
                            minimumSize: const Size(90, 30),
                            padding: const EdgeInsets.symmetric(horizontal: 15),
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
                            final Uint8List command = Uint8List.fromList(
                              utf8.encode('play-uri:T:vyse-demo.mp4'),
                            );
                            ServicesBinding.instance.defaultBinaryMessenger
                                .send(
                                  'vysetv/player',
                                  ByteData.sublistView(command),
                                )
                                ?.ignore();
                            debugPrint('VyseTV AROS: packaged A/V selected');
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(82, 30),
                            side: const BorderSide(color: Color(0x44ffffff)),
                            padding: const EdgeInsets.symmetric(horizontal: 13),
                          ),
                          child: const Text(
                            'A/V TEST',
                            style: TextStyle(fontSize: 10),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    const _SectionTitle('CONTINUE WATCHING', 'SEE ALL'),
                    const SizedBox(height: 7),
                    const Row(
                      children: [
                        Expanded(
                          child: _MediaCard(
                            'THE EXPANSE',
                            'S2 E5  •  31 min left',
                            Color(0xff24365c),
                            .68,
                          ),
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: _MediaCard(
                            'FOUNDATION',
                            'S1 E8  •  18 min left',
                            Color(0xff573047),
                            .44,
                          ),
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: _MediaCard(
                            'LIVE NEWS',
                            'HDHomeRun  •  LIVE',
                            Color(0xff264b43),
                            1,
                          ),
                        ),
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
  const _NavItem(this.label, this.selected);
  final String label;
  final bool selected;
  @override
  Widget build(BuildContext context) => Container(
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

class _MediaCard extends StatelessWidget {
  const _MediaCard(this.title, this.subtitle, this.color, this.progress);
  final String title;
  final String subtitle;
  final Color color;
  final double progress;
  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        colors: [color, Color.lerp(color, const Color(0xff090a13), .55)!],
      ),
      border: Border.all(color: const Color(0x20ffffff)),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Spacer(),
        Text(
          title,
          maxLines: 1,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: .35,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          maxLines: 1,
          style: const TextStyle(fontSize: 7.5, color: Color(0xffc0c4d6)),
        ),
        const SizedBox(height: 5),
        LinearProgressIndicator(
          value: progress,
          minHeight: 2,
          borderRadius: BorderRadius.circular(2),
          backgroundColor: const Color(0x33ffffff),
          color: const Color(0xffffa53a),
        ),
      ],
    ),
  );
}
