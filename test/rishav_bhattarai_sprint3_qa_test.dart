import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/services/chat_history_service.dart';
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

    testWidgets(
      'US-17: Floating pill prompt bar highlights on focus & detects EN/NE/Nepglish input',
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

        final capsuleFinder = find.byKey(
          const Key('us17_floating_prompt_capsule'),
        );
        final inputFinder = find.byKey(const Key('us17_prompt_text_field'));
        expect(capsuleFinder, findsOneWidget);
        expect(inputFinder, findsOneWidget);
        expect(find.byKey(const Key('us17_mic_button')), findsOneWidget);
        expect(find.byKey(const Key('us17_live_voice_button')), findsOneWidget);

        await tester.tap(inputFinder);
        await tester.pumpAndSettle();

        final capsule = tester.widget<AnimatedContainer>(capsuleFinder);
        final decoration = capsule.decoration! as BoxDecoration;
        final border = decoration.border! as Border;
        expect(border.top.color, AppColors.accent);

        await tester.enterText(
          inputFinder,
          'Gharbeti le 7 din ma nikalna milcha?',
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('us17_script_badge')),
            matching: find.text('Nepglish'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('us17_send_button')), findsOneWidget);

        await tester.enterText(inputFinder, 'घरबेटीले ७ दिनमा निकाल्न मिल्छ?');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('us17_script_badge')),
            matching: find.text('नेपाली'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'US-18: Tap Mic transcribes live partial & final English speech and logs VOICE inquiry',
      (WidgetTester tester) async {
        final engine = FallbackSpeechEngine();
        final store = InMemoryKeyValueStore();
        final dictationService = DictationService(
          speechEngine: engine,
          keyValueStore: store,
        );
        addTearDown(dictationService.dispose);
        final chatService = ChatHistoryService.localFallback(
          queryResponder: ({required query, required history, required language}) async {
            return (
              answer:
                  'Under Muluki Civil Code 2074, Sec. 394, landlords must provide 35 days written notice.',
              citations: const <String>['Muluki Civil Code 2074, Sec. 394'],
              language: language,
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
              dictationService: dictationService,
              chatHistoryService: chatService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();

        expect(engine.isListening, isTrue);
        expect(find.byKey(const Key('us17_dictation_banner')), findsOneWidget);
        expect(find.byKey(const Key('us18_sound_meter')), findsOneWidget);

        engine.emitTranscript('What is the notice period', isFinal: false);
        await tester.pumpAndSettle();

        final inputFinder = find.byKey(const Key('us17_prompt_text_field'));
        expect(
          tester.widget<TextField>(inputFinder).controller?.text,
          'What is the notice period',
        );

        engine.emitTranscript(
          'What is the notice period for residential tenancy under Muluki Dewani Samhita?',
          isFinal: true,
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<TextField>(inputFinder).controller?.text,
          'What is the notice period for residential tenancy under Muluki Dewani Samhita?',
        );
        expect(dictationService.snapshot.status, DictationStatus.completed);

        await tester.tap(find.byKey(const Key('us17_send_button')));
        await tester.pumpAndSettle();

        expect(dictationService.recordedVoiceInquiries.length, 1);
        final recorded = dictationService.recordedVoiceInquiries.first;
        expect(recorded.sender, 'VOICE');
        expect(recorded.language, 'EN');
      },
    );

    testWidgets(
      'US-18: Nepali (ne-NP) dictation & persisted language toggle across sessions',
      (WidgetTester tester) async {
        final store = InMemoryKeyValueStore();
        final engine = FallbackSpeechEngine(autoEmitSample: true);
        final dictationService = DictationService(
          speechEngine: engine,
          keyValueStore: store,
        );
        addTearDown(dictationService.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
              dictationService: dictationService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open dictation banner and toggle EN -> ने (ne-NP)
        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us18_dictation_locale_toggle')));
        await tester.pumpAndSettle();
        expect(dictationService.activeLocale, DictationLocale.neNP);

        final restored = DictationService(keyValueStore: store);
        addTearDown(restored.dispose);
        expect(await restored.loadPreferredLocale(), DictationLocale.neNP);

        // Tap Transcribe -> Nepali query populates prompt field
        await tester.tap(
          find.byKey(const Key('us17_dictation_transcribe_button')),
        );
        await tester.pumpAndSettle();

        final inputFinder = find.byKey(const Key('us17_prompt_text_field'));
        expect(
          tester.widget<TextField>(inputFinder).controller?.text,
          contains(DictationLocale.neNP.samplePrompt),
        );
      },
    );

    testWidgets(
      'US-18: Cancel restores previous draft & permission denial shows recoverable error',
      (WidgetTester tester) async {
        final cancelEngine = FallbackSpeechEngine();
        final cancelService = DictationService(
          speechEngine: cancelEngine,
          keyValueStore: InMemoryKeyValueStore(),
        );
        addTearDown(cancelService.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
              dictationService: cancelService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final inputFinder = find.byKey(const Key('us17_prompt_text_field'));
        await tester.enterText(inputFinder, 'Initial legal draft');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();

        cancelEngine.emitTranscript('extra words', isFinal: false);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(inputFinder).controller?.text,
          'Initial legal draft extra words',
        );

        await tester.tap(find.byKey(const Key('us17_dictation_cancel_button')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(inputFinder).controller?.text,
          'Initial legal draft',
        );

        final deniedService = DictationService(
          speechEngine: FallbackSpeechEngine(permissionGranted: false),
          keyValueStore: InMemoryKeyValueStore(),
        );
        addTearDown(deniedService.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
              dictationService: deniedService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();

        expect(deniedService.snapshot.status, DictationStatus.error);
        expect(
          find.byKey(const Key('us18_dictation_error_text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('us18_dictation_retry_button')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'US-18: Zero RenderFlex overflow at 360x640 while dictation banner is active',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final engine = FallbackSpeechEngine();
        final service = DictationService(
          speechEngine: engine,
          keyValueStore: InMemoryKeyValueStore(),
        );
        addTearDown(service.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'rishavbhattarai101@gmail.com',
              onSignOut: () {},
              dictationService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('us17_dictation_banner')), findsOneWidget);
      },
    );
  });
}
