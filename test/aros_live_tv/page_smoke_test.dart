import 'package:flutter_test/flutter_test.dart';
import 'package:vyse_tv/main_aros.dart' as aros;

void main() {
  testWidgets('Live TV page opens without a build exception', (tester) async {
    await tester.pumpWidget(const aros.VyseArosApp());
    await tester.tap(find.text('LIVE TV'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('ADD PLAYLIST'), findsOneWidget);
  });
}
