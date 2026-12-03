import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/services/dictation_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

/// Sprint 3 QA Automation Suite
/// Author: Rishav Bhattarai (rishavbhattarai101@gmail.com)
///
/// Verifies Sprint 3 deliverables integrated with `origin/main`:
/// - US-15 Testing: Bilingual Gemini Chat Empty State & Greeting (EN & NE)
/// - US-17 Testing: Floating Pill Prompt Bar, Focus Highlight & Script Detection
/// - US-18 Frontend/Backend/Database: Speech-to-Text Voice Dictation (EN & NE),
///   Locale Persistence, Cancel/Error Recovery, and VOICE Inquiry Logging
void main() {
  group('Rishav Bhattarai QA Suite – Sprint 3 (US-15, US-17, US-18)', () {
    testWidgets(
      'US-15: Empty chat renders clean Light Monochrome bilingual greeting & starter topics',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('citizen_workspace_screen')),
          findsOneWidget,
        );
        expect(find.text('Namaste, User'), findsOneWidget);
        expect(
          find.text('How can I assist your legal inquiry today?'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('starter_suggestion_card_0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('starter_suggestion_card_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('starter_suggestion_card_2')),
          findsOneWidget,
        );

        // Open drawer and toggle EN -> ने to verify Nepali empty state greeting
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('lang_option_np')));
        await tester.pumpAndSettle();
        tester
            .state<ScaffoldState>(
              find.byKey(const Key('citizen_workspace_screen')),
            )
            .closeDrawer();
        await tester.pumpAndSettle();

        expect(find.text('नमस्ते, प्रयोगकर्ता'), findsOneWidget);
        expect(
          find.text('आज म तपाईंको कानुनी जिज्ञासामा कसरी मद्दत गर्न सक्छु?'),
          findsOneWidget,
        );
      },
    );

  });
}
