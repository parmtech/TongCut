import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/main.dart';

void main() {
  testWidgets('home shell shows TongCut branding', (tester) async {
    await tester.pumpWidget(const TongCutApp());
    expect(find.text('TongCut'), findsOneWidget);
    expect(find.text('Offline premium video editor'), findsOneWidget);
  });
}
