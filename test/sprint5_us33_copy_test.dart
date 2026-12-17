import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/view/chat/widgets/statute_bottom_sheet.dart';

void main() {
  testWidgets('US-33 QA: copies active English or Nepali verbatim statute to clipboard', (
    WidgetTester tester,
  ) async {
    String? clipboardContent;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>;
        clipboardContent = args['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final statute = NepalStatuteCatalog.lookup('Muluki Dewani 2074, Sec. 386');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatuteBottomSheet(statute: statute),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('statute_copy_text_button')));
    await tester.pumpAndSettle();

    expect(clipboardContent, contains('Muluki Dewani 2074, Sec. 386'));
    expect(clipboardContent, contains('35 days prior written notice'));
    expect(find.text('Copied'), findsOneWidget);
    expect(find.text('Verbatim statute copied to clipboard.'), findsWidgets);

    await tester.tap(find.byKey(const Key('statute_tab_nepali')));
    await tester.pumpAndSettle();
    expect(find.text('Copy Text'), findsOneWidget);

    await tester.tap(find.byKey(const Key('statute_copy_text_button')));
    await tester.pumpAndSettle();

    expect(clipboardContent, contains('दफा ३८६'));
    expect(find.text('आधिकारिक मूल पाठ क्लिपबोर्डमा कपी गरियो।'), findsWidgets);
  });
}
