import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/services/prompt_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sprint 4 — US-23 Nepglish NLP & LegalAssessmentSections', () {
    test('Detects and normalizes Romanized Nepglish eviction query', () {
      const query = 'Gharbeti le 7 din ma nikalna milcha?';
      expect(PromptScriptDetector.detect(query), DetectedInputScript.nepglish);

      final normalized = PromptScriptDetector.normalizeNepglishForRag(query);
      expect(normalized, contains('landlord'));
      expect(normalized, contains('days'));
      expect(normalized, contains('evict'));

      final reply = PromptBackendService.buildGroundedFallbackReply(
        query: query,
        language: 'EN',
      );
      expect(reply.citations, isNotEmpty);
      expect(reply.citations.join(' '), contains('Muluki Civil Code 2074'));
    });

    test('LegalAssessmentSections parses takeaways and नेपाली कानुनी सार', () {
      const sample = '''
**Residential Tenancy Analysis**:
1. **35-Day Notice Mandate**: Landlords must give 35 days written notice [Muluki Civil Code 2074, Sec. 394].
2. **Written Lease Requirement**: Rent above NPR 20,000 requires a written contract [Sec. 386].
3. **Security Deposit Refund**: Deposits must be returned upon lawful handover [Sec. 391].

नेपाली कानुनी सार: मुलुकी देवानी संहिता, २०७४ अनुसार ३५ दिनको पूर्व सूचना बिना घर खाली गराउन मिल्दैन।
Note: Informational only.
''';

      final parsed = LegalAssessmentSections.parse(sample);
      expect(parsed.englishAnalysis, contains('Residential Tenancy Analysis'));
      expect(parsed.takeaways.length, 3);
      expect(parsed.takeaways[0].number, '01');
      expect(parsed.takeaways[0].title, '35-Day Notice Mandate');
      expect(parsed.takeaways[1].number, '02');
      expect(parsed.takeaways[2].number, '03');
      expect(parsed.nepaliSummary, contains('३५ दिनको पूर्व सूचना'));
      expect(parsed.note, contains('Informational only'));
    });
  });

  group('Sprint 4 — US-24 SSE Streaming & US-27 Persistence', () {
    test('PromptBackendService streams SSE tokens from /api/v1/chat/stream', () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/api/v1/chat/stream') {
          req.response.statusCode = 200;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write(
            'event: meta\n'
            'data: ${jsonEncode({'language': 'EN', 'citations': [{'citation_label': 'Muluki Civil Code 2074, Sec. 394'}]})}\n\n',
          );
          req.response.write(
            'event: token\n'
            'data: ${jsonEncode({'delta': '1. **35-Day Notice**: '})}\n\n',
          );
          req.response.write(
            'event: token\n'
            'data: ${jsonEncode({'delta': 'Written notice is mandatory.'})}\n\n',
          );
          req.response.write(
            'event: done\n'
            'data: ${jsonEncode({
              'answer': '1. **35-Day Notice**: Written notice is mandatory.',
              'language': 'EN',
              'citations': ['Muluki Civil Code 2074, Sec. 394'],
              'provider': 'gemini',
              'model': 'gemini-2.5-flash',
              'used_rag': true,
            })}\n\n',
          );
          await req.response.close();
        }
      });

      final store = InMemoryKeyValueStore();
      final db = PromptDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'sprint4_user',
      );
      final service = PromptBackendService(
        databaseService: db,
        userId: 'sprint4_user',
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(service.dispose);

      final streamedStates = <bool>[];
      service.addListener(() {
        final assistants =
            service.messages.where((m) => m.sender == 'ASSISTANT').toList();
        if (assistants.isNotEmpty) {
          streamedStates.add(assistants.last.isStreaming);
        }
      });

      final result = await service.submitPrompt('Gharbeti le 7 din ma nikalna milcha?');
      expect(result, isNotNull);
      expect(result!.isStreaming, isFalse);
      expect(result.content, contains('35-Day Notice'));
      expect(result.citations, contains('Muluki Civil Code 2074, Sec. 394'));
      expect(streamedStates, contains(true));

      final persisted = await db.getMessages(service.chatId, userId: 'sprint4_user');
      expect(persisted.length, 2);
      expect(persisted.last.content, contains('35-Day Notice'));
    });
  });

  group('Sprint 4 — US-24, US-25, US-26, US-28 Workspace Widget Tests', () {
    testWidgets(
      'Renders streaming Legal Assessment card, numbered takeaways, Copy/Verify/Share/Feedback actions, and sticky + NEW header',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final streamController = StreamController<PromptStreamEvent>();
        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'ui_user',
        );
        final backend = PromptBackendService(
          databaseService: db,
          userId: 'ui_user',
          streamTransport: (_, _, _, _) => streamController.stream,
        );
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'citizen@wakil.gov.np',
              userId: 'ui_user',
              promptBackendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Submit Nepglish query
        await tester.enterText(
          find.byKey(const Key('us17_prompt_text_field')),
          'Gharbeti le 7 din ma nikalna milcha?',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('us17_send_button')));
        await tester.pump();

        // Emit first streaming chunk
        streamController.add(
          const PromptStreamEvent(
            citations: <String>['Muluki Civil Code 2074, Sec. 394'],
            language: 'EN',
          ),
        );
        streamController.add(
          const PromptStreamEvent(
            tokenDelta:
                '1. **35-Day Notice**: A landlord cannot evict in 7 days.\n',
          ),
        );
        await tester.pump();

        expect(find.text('Streaming...'), findsOneWidget);
        expect(find.byKey(const Key('sticky_thread_header')), findsOneWidget);
        expect(find.byKey(const Key('sticky_new_chat_button')), findsOneWidget);

        // Complete stream
        streamController.add(
          PromptStreamEvent(
            finalReply: PromptRagReply(
              answer:
                  'Under the Muluki Civil Code 2074:\n'
                  '1. **35-Day Notice Mandate**: Landlords must give 35 days prior written notice [Sec. 394].\n'
                  '2. **Deposit Refund**: Security deposit must be returned upon handover [Sec. 391].\n'
                  '3. **Written Lease**: Mandatory for rent over NPR 20,000/month [Sec. 386].',
              language: 'EN',
              citations: const <String>[
                'Muluki Civil Code 2074, Sec. 394',
                'Muluki Civil Code 2074, Sec. 391',
              ],
            ),
          ),
        );
        await streamController.close();
        await tester.pumpAndSettle();

        final assistantMsg =
            backend.messages.firstWhere((m) => m.sender == 'ASSISTANT');
        final msgId = assistantMsg.id;

        // US-24: Legal Assessment card + नेपाली कानुनी सार box
        expect(
          find.byKey(ValueKey<String>('legal_assessment_card_$msgId')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('nepali_legal_summary_box_$msgId')),
          findsOneWidget,
        );
        expect(find.text('नेपाली कानुनी सार'), findsOneWidget);

        // US-25: Numbered takeaway sub-cards (01, 02, 03)
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_card_${msgId}_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_card_${msgId}_2')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_card_${msgId}_3')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_code_${msgId}_01')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_code_${msgId}_02')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('statutory_takeaway_code_${msgId}_03')),
          findsOneWidget,
        );

        // US-26: Copy, Verify, Share, Thumbs Up/Down
        final copyBtn = find.byKey(ValueKey<String>('action_copy_$msgId'));
        await tester.ensureVisible(copyBtn);
        await tester.tap(copyBtn);
        await tester.pumpAndSettle();
        expect(copiedText, contains('35-Day Notice Mandate'));
        expect(find.text('Legal opinion copied to clipboard'), findsOneWidget);

        final shareBtn = find.byKey(ValueKey<String>('action_share_$msgId'));
        await tester.tap(shareBtn);
        await tester.pumpAndSettle();
        expect(copiedText, contains('WakilAI — Legal Assessment (Nepal)'));

        final verifyBtn = find.byKey(ValueKey<String>('action_verify_$msgId'));
        await tester.tap(verifyBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('verify_citations_sheet')), findsOneWidget);
        expect(find.text('Statutory Grounding Verification'), findsOneWidget);
        // Dismiss bottom sheet
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();

        final thumbsDownBtn =
            find.byKey(ValueKey<String>('action_thumbs_down_$msgId'));
        await tester.tap(thumbsDownBtn);
        await tester.pumpAndSettle();
        final flaggedMsg = backend.messages.firstWhere((m) => m.id == msgId);
        expect(flaggedMsg.feedback, 'down');
        expect(flaggedMsg.flagged, isTrue);

        // US-28: Sticky + NEW button starts a fresh inquiry
        await tester.tap(find.byKey(const Key('sticky_new_chat_button')));
        await tester.pumpAndSettle();
        expect(backend.messages, isEmpty);
      },
    );
  });
}
