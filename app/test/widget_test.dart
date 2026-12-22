import 'package:flutter_test/flutter_test.dart';
import 'package:neiwang_ssh/main.dart';

void main() {
  testWidgets('空主机列表时给出引导文案', (tester) async {
    await tester.pumpWidget(const NeiwangApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有主机'), findsOneWidget);
  });
}
