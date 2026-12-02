import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/main_aros.dart' as aros;

void main() {
  testWidgets('Ten-foot home and guide open without a build exception', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(640, 360));
    await tester.pumpWidget(const aros.VyseArosApp());

    expect(find.text('LIVE TELEVISION'), findsOneWidget);
    expect(find.text('HDHomeRun'), findsOneWidget);
    expect(find.text('M3U / IPTV'), findsOneWidget);

    await tester.tap(find.text('LIVE TV').first);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('LIVE GUIDE'), findsOneWidget);
    expect(find.text('WATCH'), findsOneWidget);
    expect(find.text('CHANNELS'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });
}
