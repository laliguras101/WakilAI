import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/view/chat/widgets/grounding_citation_chips.dart';

void main() {
  group('US-29 QA — Grounding Citation Chips', () {
    testWidgets('renders monospace statute and NKP chips and handles taps', (
      WidgetTester tester,
    ) async {
      String? tappedCitation;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroundingCitationChips(
              messageId: 'msg_42',
              citations: const <String>[
                'Muluki Dewani 2074, Sec. 391',
                'NKP 2078 Decision #10245',
              ],
              onTapCitation: (citation) => tappedCitation = citation,
            ),
          ),
        ),
      );

      final chip0 = find.byKey(const ValueKey<String>('us17_citation_msg_42_0'));
      final chip1 = find.byKey(const ValueKey<String>('us17_citation_msg_42_1'));
      expect(chip0, findsOneWidget);
      expect(chip1, findsOneWidget);

      final textWidget = tester.widget<Text>(
        find.text('Muluki Dewani 2074, Sec. 391'),
      );
      expect(textWidget.style?.fontFamily, 'monospace');
      expect(find.byIcon(Icons.gavel_outlined), findsOneWidget);
      expect(find.byIcon(Icons.balance_outlined), findsOneWidget);

      await tester.tap(chip1);
      await tester.pump();
      expect(tappedCitation, 'NKP 2078 Decision #10245');
    });

    testWidgets('renders nothing when citations list is empty', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GroundingCitationChips(
              messageId: 'msg_empty',
              citations: <String>[],
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey<String>('grounding_citation_chips_msg_empty')),
        findsNothing,
      );
    });
  });
}
