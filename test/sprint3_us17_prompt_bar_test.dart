import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/chat/widgets/floating_prompt_bar.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const mobileViewport = Size(390, 844);
  const testViewport = Size(800, 600);
  const viewports = <({String label, Size size})>[
    (label: '390x844 mobile', size: mobileViewport),
    (label: '800x600 test', size: testViewport),
  ];

  void configureViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  group('US-17 Unit — PromptScriptDetector & PromptModels', () {
    test('detects english, nepali Devanagari, and nepglish inputs accurately', () {
      expect(PromptScriptDetector.detect(''), DetectedInputScript.english);
      expect(PromptScriptDetector.detect('   '), DetectedInputScript.english);
      expect(
        PromptScriptDetector.detect(
          'Analyze a residential tenancy agreement in Nepal',
        ),
        DetectedInputScript.english,
      );
      expect(
        PromptScriptDetector.detect('घरबहाल धरौटी फिर्ता कानून के छ?'),
        DetectedInputScript.nepali,
      );
      expect(
        PromptScriptDetector.detect('Nepal को संविधान 2072 धारा 18'),
        DetectedInputScript.nepali,
      );
      expect(
        PromptScriptDetector.detect('Gharbahal dafa 391 ke ho?'),
        DetectedInputScript.nepglish,
      );
      expect(
        PromptScriptDetector.detect('samvidhan ma nagarikta ko kanun kasto chha?'),
        DetectedInputScript.nepglish,
      );
      expect(
        PromptScriptDetector.detect('mero ho ra'),
        DetectedInputScript.nepglish,
      );
      expect(
        PromptScriptDetector.detect('office ma meeting'),
        DetectedInputScript.english,
      );

      expect(DetectedInputScript.english.badgeLabel, 'EN');
      expect(DetectedInputScript.english.apiLanguage, 'EN');
      expect(DetectedInputScript.nepali.badgeLabel, 'नेपाली');
      expect(DetectedInputScript.nepali.apiLanguage, 'NP');
      expect(DetectedInputScript.nepglish.badgeLabel, 'Nepglish');
      expect(DetectedInputScript.nepglish.apiLanguage, 'EN');
    });

    test('PromptInputModality wire values and PromptRagReply parsing work', () {
      expect(PromptInputModality.text.wireValue, 'text');
      expect(PromptInputModality.text.wireString, 'text');
      expect(PromptInputModality.voiceDictation.wireValue, 'mic_dictation');
      expect(PromptInputModality.liveVoice.wireValue, 'live_voice');

      expect(
        PromptInputModality.fromWireValue('mic_dictation'),
        PromptInputModality.voiceDictation,
      );
      expect(
        PromptInputModality.fromWireValue('live_voice'),
        PromptInputModality.liveVoice,
      );
      expect(
        PromptInputModality.fromWireValue('unknown'),
        PromptInputModality.text,
      );

      final reply = PromptRagReply.fromChatResponseJson(<String, dynamic>{
        'answer': 'Tenant deposit must be refunded after handover.',
        'language': 'np',
        'provider': 'gemini',
        'model': 'gemini-2.5-flash',
        'used_rag': true,
        'used_web_search': false,
        'latency_ms': 142.5,
        'citations': <dynamic>[
          <String, dynamic>{
            'citation_label': 'Muluki Civil Code 2074, Sec. 391',
          },
          <String, dynamic>{
            'act_name': 'Constitution of Nepal 2072',
            'section_num': '18',
          },
          'Labor Act 2074, Sec. 10',
        ],
      });

      expect(reply.answer, 'Tenant deposit must be refunded after handover.');
      expect(reply.language, 'NP');
      expect(reply.usedRag, isTrue);
      expect(reply.isFallback, isFalse);
      expect(reply.latencyMs, 142.5);
      expect(reply.citations, <String>[
        'Muluki Civil Code 2074, Sec. 391',
        'Constitution of Nepal 2072, Sec. 18',
        'Labor Act 2074, Sec. 10',
      ]);
    });

    test(
      'PromptChatSessionRecord and PromptMessageRecord match firebase-blueprint.json',
      () {
        final createdAt = DateTime.utc(2026, 12, 1, 10, 0, 0);
        final updatedAt = DateTime.utc(2026, 12, 1, 10, 5, 0);

        final session = PromptChatSessionRecord(
          id: 'chat_101',
          userId: 'uid_citizen_1',
          title: 'Tenancy Deposit Inquiry',
          lastMessage: 'Refund required under Sec. 391',
          pinned: true,
          language: 'np',
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        final sessionMap = session.toFirestoreMap();
        expect(sessionMap.keys, containsAll(<String>[
          'userId',
          'title',
          'lastMessage',
          'pinned',
          'language',
          'createdAt',
          'updatedAt',
        ]));
        expect(sessionMap['language'], 'NP');
        expect(sessionMap['pinned'], isTrue);
        expect(
          PromptChatSessionRecord.fromJson(session.toJson()),
          equals(session),
        );

        final message = PromptMessageRecord(
          id: 'msg_201',
          userId: 'uid_citizen_1',
          chatId: 'chat_101',
          sender: 'voice',
          content: 'Gharbahal dafa 391 ke ho?',
          modality: PromptInputModality.liveVoice,
          detectedScript: DetectedInputScript.nepglish,
          citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: createdAt,
        );
        final messageMap = message.toFirestoreMap();
        expect(messageMap.keys, containsAll(<String>[
          'userId',
          'chatId',
          'sender',
          'content',
          'citations',
          'hasCanvasDoc',
          'canvasDocId',
          'flagged',
          'createdAt',
        ]));
        expect(messageMap['sender'], 'VOICE');
        expect(messageMap['modality'], 'live_voice');
        expect(messageMap['detectedScript'], 'nepglish');
        expect(
          PromptMessageRecord.fromJson(message.toJson()),
          equals(message),
        );
      },
    );
  });

  group('US-17 Database — PromptDatabaseService (InMemoryKeyValueStore)', () {
    setUp(FirebaseBootstrap.resetForTesting);
    tearDown(FirebaseBootstrap.resetForTesting);

    test('persists, loads, and clears prompt drafts and history', () async {
      final store = InMemoryKeyValueStore();
      final db = PromptDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'uid_db_1',
      );

      expect(db.isFirestoreLive, isFalse);
      expect(await db.loadDraft(), isNull);

      await db.saveDraft('Muluki Civil Code Sec 391');
      expect(await db.loadDraft(), 'Muluki Civil Code Sec 391');

      await db.saveDraft('');
      expect(await db.loadDraft(), isNull);

      await db.saveDraft('Second draft');
      expect(await db.loadDraft(), 'Second draft');
      await db.clearDraft();
      expect(await db.loadDraft(), isNull);

      await db.addPromptToHistory('First prompt');
      await db.addPromptToHistory('Second prompt');
      await db.addPromptToHistory('First prompt');
      expect(await db.loadPromptHistory(), <String>[
        'First prompt',
        'Second prompt',
      ]);

      await db.savePromptHistory(
        const <String>['A', 'B', 'A', 'C', 'D'],
        maxEntries: 3,
      );
      expect(await db.loadPromptHistory(), <String>['A', 'B', 'C']);
    });

    test(
      'stores sessions and messages and guards against offline Firestore errors',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => throw StateError('Firestore offline'),
          defaultUserId: 'uid_offline',
        );

        expect(db.isFirestoreLive, isFalse);

        final t1 = DateTime.utc(2026, 12, 1, 9, 0, 0);
        final t2 = DateTime.utc(2026, 12, 1, 9, 5, 0);

        final s1 = PromptChatSessionRecord(
          id: 'chat_1',
          userId: 'uid_offline',
          title: 'Older chat',
          lastMessage: 'First answer',
          createdAt: t1,
          updatedAt: t1,
        );
        final s2 = PromptChatSessionRecord(
          id: 'chat_2',
          userId: 'uid_offline',
          title: 'Newer chat',
          lastMessage: 'Second answer',
          createdAt: t2,
          updatedAt: t2,
        );

        await db.upsertSession(s1);
        await db.upsertSession(s2);

        final sessions = await db.getSessions();
        expect(sessions.map((s) => s.id).toList(), <String>['chat_2', 'chat_1']);

        final m2 = PromptMessageRecord(
          id: 'msg_2',
          userId: 'uid_offline',
          chatId: 'chat_1',
          sender: 'ASSISTANT',
          content: 'Reply',
          citations: const <String>['Constitution of Nepal 2072, Art. 18'],
          createdAt: t2,
        );
        final m1 = PromptMessageRecord(
          id: 'msg_1',
          userId: 'uid_offline',
          chatId: 'chat_1',
          sender: 'USER',
          content: 'Question',
          createdAt: t1,
        );

        await db.insertMessage(m2);
        await db.insertMessage(m1);

        final messages = await db.getMessages('chat_1');
        expect(messages.map((m) => m.id).toList(), <String>['msg_1', 'msg_2']);

        await db.deleteSession('chat_1');
        expect(await db.getMessages('chat_1'), isEmpty);
        expect(
          (await db.getSessions()).map((s) => s.id).toList(),
          <String>['chat_2'],
        );
      },
    );
  });

  group('US-17 Backend — PromptBackendService', () {
    test(
      'dispatches ChatRequest payload via mock transport and persists records',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_backend',
        );

        String? capturedQuery;
        String? capturedLanguage;
        PromptInputModality? capturedModality;
        List<PromptMessageRecord>? capturedHistory;

        final service = PromptBackendService(
          databaseService: db,
          userId: 'uid_backend',
          initialChatId: 'chat_backend_1',
          transport: (query, language, modality, history) async {
            capturedQuery = query;
            capturedLanguage = language;
            capturedModality = modality;
            capturedHistory = history;
            return PromptRagReply(
              answer: 'Written agreement required for rent over NPR 20,000.',
              language: language,
              citations: const <String>['Muluki Civil Code 2074, Sec. 386'],
              provider: 'gemini',
              model: 'gemini-2.5-flash',
              usedRag: true,
            );
          },
        );
        addTearDown(service.dispose);

        expect(
          PromptBackendService.defaultBackendBaseUrl(),
          'http://127.0.0.1:8000',
        );

        final payload = PromptBackendService.buildChatRequestPayload(
          query: 'Gharbahal dafa 386 ke ho?',
          language: 'EN',
          modality: PromptInputModality.voiceDictation,
          history: <PromptMessageRecord>[
            PromptMessageRecord(
              id: 'm0',
              userId: 'uid_backend',
              chatId: 'chat_backend_1',
              sender: 'USER',
              content: 'Namaste',
              createdAt: DateTime.utc(2026, 12, 1),
            ),
          ],
        );
        expect(payload['query'], 'Gharbahal dafa 386 ke ho?');
        expect(payload['language'], 'EN');
        expect(payload['input_modality'], 'mic_dictation');
        expect(payload['use_rag'], isTrue);
        expect(payload['top_k'], 6);
        expect((payload['history'] as List).length, 1);

        // Empty query produces validation error without calling transport.
        expect(await service.submitPrompt('   '), isNull);
        expect(service.lastError, isNotNull);

        // Mic dictation toggle & transcript append.
        service.toggleMicDictation();
        expect(service.isDictating, isTrue);
        expect(service.modality, PromptInputModality.voiceDictation);

        await service.appendDictationTranscript('Gharbahal dafa 386 ke ho?');
        expect(service.draft, 'Gharbahal dafa 386 ke ho?');
        expect(service.detectedScript, DetectedInputScript.nepglish);

        final replyMessage = await service.submitPrompt();
        expect(replyMessage, isNotNull);
        expect(capturedQuery, 'Gharbahal dafa 386 ke ho?');
        expect(capturedLanguage, 'EN');
        expect(capturedModality, PromptInputModality.voiceDictation);
        expect(capturedHistory, isEmpty);

        expect(service.draft, isEmpty);
        expect(service.isDictating, isFalse);
        expect(service.messages.length, 2);
        expect(service.messages[0].sender, 'USER');
        expect(service.messages[0].modality, PromptInputModality.voiceDictation);
        expect(service.messages[1].sender, 'ASSISTANT');
        expect(
          service.messages[1].citations,
          const <String>['Muluki Civil Code 2074, Sec. 386'],
        );
        expect(await db.loadDraft(userId: 'uid_backend'), isNull);
        expect(
          (await db.getMessages('chat_backend_1', userId: 'uid_backend')).length,
          2,
        );
        expect(
          (await db.getSessions(userId: 'uid_backend')).single.id,
          'chat_backend_1',
        );
      },
    );

    test(
      'surfaces a localized error offline (no fabricated reply) and handles Live Voice + New Chat',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_fallback',
        );

        final service = PromptBackendService(
          databaseService: db,
          userId: 'uid_fallback',
          initialChatId: 'chat_fallback_1',
          transport: (_, _, _, _) async {
            throw StateError('Local FastAPI unreachable');
          },
        );
        addTearDown(service.dispose);

        // Nepali Devanagari live voice prompt with unreachable backend must fail
        // cleanly: localized error, restored draft, no assistant message stored.
        const nepaliQuery = 'घरबहाल धरौटी फिर्ता कानून के छ?';
        final nepaliReply = await service.submitLiveVoicePrompt(nepaliQuery);
        expect(nepaliReply, isNull);
        expect(service.lastReply, isNull);
        expect(service.lastError, isNotNull);
        expect(service.lastError, contains('वाकिल कानुनी सेवा'));
        expect(service.messages, isEmpty);
        expect(service.draft, nepaliQuery);
        expect(service.detectedScript, DetectedInputScript.nepali);
        expect(
          await db.getMessages('chat_fallback_1', userId: 'uid_fallback'),
          isEmpty,
        );
        expect(await db.getSessions(userId: 'uid_fallback'), isEmpty);

        service.stopLiveVoice();
        expect(service.isLiveVoiceActive, isFalse);
        expect(service.modality, PromptInputModality.text);

        // Start a fresh conversation clears state; the failed session stays empty.
        await service.startNewConversation();
        expect(service.chatId, isNot('chat_fallback_1'));
        expect(service.messages, isEmpty);
        expect(service.hasMessages, isFalse);
        expect(service.lastError, isNull);

        await service.loadSession('chat_fallback_1');
        expect(service.chatId, 'chat_fallback_1');
        expect(service.messages, isEmpty);
      },
    );

    test(
      'US-21: setPreferredLanguage(NP) forces NP for EN/Roman queries, localizes errors & dictation, while EN preserves Devanagari auto-detection',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_us21_backend',
        );
        final capturedLanguages = <String>[];

        final service = PromptBackendService(
          databaseService: db,
          userId: 'uid_us21_backend',
          transport: (query, language, modality, history) async {
            capturedLanguages.add(language);
            return PromptRagReply(
              answer: 'Reply ($language)',
              language: language,
              citations: const <String>['Constitution of Nepal 2072, Art. 1'],
            );
          },
        );
        addTearDown(service.dispose);

        // Under default 'EN': English sends 'EN', Devanagari auto-detects 'NP'.
        expect(service.preferredLanguage, 'EN');
        expect(await service.submitPrompt('   '), isNull);
        expect(
          service.lastError,
          'Please enter a legal question before sending.',
        );
        expect(
          service.dictationSamples.first,
          'Explain residential tenant security deposit rights in Nepal',
        );

        await service.submitPrompt('Explain tenant deposit rights');
        await service.submitPrompt('घरबहाल धरौटी फिर्ता कानून के छ?');
        expect(capturedLanguages, <String>['EN', 'NP']);

        // Under 'NP': English and Romanized Nepglish both send 'NP'.
        service.setPreferredLanguage('ने');
        expect(service.preferredLanguage, 'NP');

        expect(await service.submitPrompt('   '), isNull);
        expect(
          service.lastError,
          'कृपया कानुनी प्रश्न लेख्नुहोस् वा माइक्रोफोन थिच्नुहोस्।',
        );

        final dictationText = await service.startDictation(populateDraft: true);
        expect(
          dictationText,
          'नेपालमा आवासीय घरबहाल सम्झौता र धरौटी फिर्ता कानून के छ?',
        );
        expect(
          service.voicePromptMessage,
          'नेपाली वा अंग्रेजीमा कानुनी प्रश्न बोल्नुहोस्...',
        );
        expect(service.dictationSamples.first, dictationText);

        await service.submitPrompt('Explain tenant deposit rights');
        await service.submitPrompt('Gharbahal dafa 391 ke ho?');
        expect(capturedLanguages.sublist(2), <String>['NP', 'NP']);

        expect(await service.submitVoiceTranscript('   '), isNull);
        expect(
          service.lastError,
          'आवाज पहिचान भएन। कृपया पुनः बोल्नुहोस् वा कानुनी प्रश्न लेख्नुहोस्।',
        );
      },
    );
  });

  group('US-17 Widget — FloatingPromptBar', () {
    testWidgets(
      'highlights border on focus, detects EN/Nepali/Nepglish badge, toggles Mic dictation & Live Voice',
      (WidgetTester tester) async {
        configureViewport(tester, mobileViewport);

        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
        );
        final service = PromptBackendService(
          databaseService: db,
          transport: (query, language, modality, history) async {
            return PromptRagReply(
              answer: 'Mock reply for $query ($modality)',
              language: language,
              citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
            );
          },
        );
        addTearDown(service.dispose);

        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: FloatingPromptBar(
                  controller: controller,
                  focusNode: focusNode,
                  backendService: service,
                  onRequestDictation: () async => 'Gharbahal dafa 391 ke ho?',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Unfocused border check + idle 4-bar waveform button
        AnimatedContainer capsule() => tester.widget<AnimatedContainer>(
              find.byKey(const Key('us17_floating_prompt_capsule')),
            );
        BoxDecoration capsuleDecoration() =>
            capsule().decoration! as BoxDecoration;

        expect(
          (capsuleDecoration().border! as Border).top.color,
          AppColors.hairline,
        );
        expect((capsuleDecoration().border! as Border).top.width, 1.0);
        expect(
          capsuleDecoration().color,
          AppColors.surfaceLow.withValues(alpha: 0.9),
        );
        expect(find.byKey(const Key('us17_script_badge')), findsNothing);
        expect(find.byKey(const Key('us17_live_voice_button')), findsOneWidget);
        expect(find.byKey(const Key('us17_send_button')), findsNothing);

        // Verify 4 waveform bars [8, 14, 16, 10] inside idle Live Voice button
        final liveVoiceFinder = find.byKey(const Key('us17_live_voice_button'));
        final barContainers = tester.widgetList<Container>(
          find.descendant(
            of: liveVoiceFinder,
            matching: find.byType(Container),
          ),
        );
        final barHeights = barContainers
            .map((c) => c.constraints?.maxHeight)
            .whereType<double>()
            .toList();
        expect(barHeights, <double>[8.0, 14.0, 16.0, 10.0]);

        // Tapping prompt field highlights border with AppColors.accent
        await tester.tap(find.byKey(const Key('us17_prompt_text_field')));
        await tester.pumpAndSettle();
        expect(focusNode.hasFocus, isTrue);
        expect(
          (capsuleDecoration().border! as Border).top.color,
          AppColors.accent,
        );
        expect((capsuleDecoration().border! as Border).top.width, 1.6);
        expect(capsuleDecoration().color, AppColors.surfacePure);

        // English input -> EN badge + Send button replaces Live Voice
        await tester.enterText(
          find.byKey(const Key('us17_prompt_text_field')),
          'Explain residential lease termination notice in Nepal',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_script_badge')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('us17_script_badge')),
            matching: find.text('EN'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('us17_send_button')), findsOneWidget);
        expect(find.byKey(const Key('us17_live_voice_button')), findsNothing);

        // Nepali Devanagari input -> नेपाली badge
        await tester.enterText(
          find.byKey(const Key('us17_prompt_text_field')),
          'घरबहाल धरौटी फिर्ता कानून के छ?',
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('us17_script_badge')),
            matching: find.text('नेपाली'),
          ),
          findsOneWidget,
        );

        // Clear text -> idle waveform returns
        await tester.enterText(
          find.byKey(const Key('us17_prompt_text_field')),
          '',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_live_voice_button')), findsOneWidget);

        // Toggle Mic dictation -> banner appears -> Transcribe inserts Nepglish text
        await tester.tap(find.byKey(const Key('us17_mic_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_dictation_banner')), findsOneWidget);
        expect(service.isDictating, isTrue);

        await tester.tap(
          find.byKey(const Key('us17_dictation_transcribe_button')),
        );
        await tester.pumpAndSettle();
        expect(controller.text, 'Gharbahal dafa 391 ke ho?');
        expect(
          find.descendant(
            of: find.byKey(const Key('us17_script_badge')),
            matching: find.text('Nepglish'),
          ),
          findsOneWidget,
        );

        // Cancel dictation banner cleanly
        await tester.tap(find.byKey(const Key('us17_dictation_cancel_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_dictation_banner')), findsNothing);
        expect(service.isDictating, isFalse);

        // Clear text & open Live Voice sheet -> verify presets and close action
        await tester.enterText(
          find.byKey(const Key('us17_prompt_text_field')),
          '',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_live_voice_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_live_voice_sheet')), findsOneWidget);
        expect(service.isLiveVoiceActive, isTrue);

        await tester.tap(find.byKey(const Key('us17_live_voice_close_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_live_voice_sheet')), findsNothing);
        expect(service.isLiveVoiceActive, isFalse);
      },
    );

    for (final vp in viewports) {
      testWidgets(
        'US-21: standalone FloatingPromptBar(preferredLanguage: NP) localizes dictation, Live Voice, empty error, and syncs RAG language (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          final store = InMemoryKeyValueStore();
          final db = PromptDatabaseService(
            store: store,
            firestoreProvider: () => null,
            defaultUserId: 'uid_prompt_np_${vp.size.width.toInt()}',
          );
          final capturedLanguages = <String>[];
          final service = PromptBackendService(
            databaseService: db,
            userId: 'uid_prompt_np_${vp.size.width.toInt()}',
            transport: (query, language, modality, history) async {
              capturedLanguages.add(language);
              return PromptRagReply(
                answer: 'Nepali answer for $query ($language)',
                language: language,
                citations: const <String>['मुलुकी देवानी संहिता, २०७४, दफा ३९१'],
              );
            },
          );
          addTearDown(service.dispose);

          final controller = TextEditingController();
          final focusNode = FocusNode();
          addTearDown(controller.dispose);
          addTearDown(focusNode.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: FloatingPromptBar(
                    controller: controller,
                    focusNode: focusNode,
                    backendService: service,
                    preferredLanguage: 'NP',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // initState synced PromptBackendService.preferredLanguage -> 'NP'.
          expect(service.preferredLanguage, 'NP');
          expect(find.text('वकिललाई सोध्नुहोस्...'), findsOneWidget);

          // Empty prompt submit produces Nepali validation banner.
          await tester.tap(find.byKey(const Key('us17_prompt_text_field')));
          await tester.pumpAndSettle();
          await tester.testTextInput.receiveAction(TextInputAction.send);
          await tester.pumpAndSettle();
          expect(
            find.text('कृपया कानुनी प्रश्न लेख्नुहोस् वा माइक्रोफोन थिच्नुहोस्।'),
            findsOneWidget,
          );

          // English text submitted under standalone NP sends language 'NP'.
          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            'Tenant security deposit rights',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();
          expect(capturedLanguages, <String>['NP']);

          // Mic opens localized Nepali dictation banner & Transcribe inserts Nepali sample.
          await tester.tap(find.byKey(const Key('us17_mic_button')));
          await tester.pumpAndSettle();
          expect(find.text('आवाज डिक्टेसन सक्रिय छ'), findsOneWidget);
          expect(find.text('ट्रान्सक्राइब'), findsOneWidget);
          expect(find.text('रद्द गर्नुहोस्'), findsOneWidget);

          await tester.tap(
            find.byKey(const Key('us17_dictation_transcribe_button')),
          );
          await tester.pumpAndSettle();
          expect(controller.text, 'घरबहाल धरौटी फिर्ता कानून के छ?');

          await tester.tap(
            find.byKey(const Key('us17_dictation_cancel_button')),
          );
          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            '',
          );
          await tester.pumpAndSettle();

          // Live Voice modal renders in Nepali without overflow & sends 'NP'.
          await tester.tap(find.byKey(const Key('us17_live_voice_button')));
          await tester.pumpAndSettle();
          expect(find.text('वकिल प्रत्यक्ष आवाज'), findsOneWidget);
          expect(find.text('प्रत्यक्ष'), findsOneWidget);
          expect(find.text('बोलेको प्रश्न पठाउनुहोस्'), findsOneWidget);
          expect(find.text('टेक्स्ट मोडमा फर्कनुहोस्'), findsOneWidget);

          await tester.tap(
            find.byKey(const Key('us17_live_voice_submit_button')),
          );
          await tester.pumpAndSettle();
          expect(capturedLanguages, <String>['NP', 'NP']);

          // didUpdateWidget syncs language changes back to 'EN'.
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: FloatingPromptBar(
                    controller: controller,
                    focusNode: focusNode,
                    backendService: service,
                    preferredLanguage: 'EN',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(service.preferredLanguage, 'EN');
          expect(find.text('Ask Wakil...'), findsOneWidget);
        },
      );
    }
  });

  group('US-17 Integration — MainWorkspaceScreen End-to-End', () {
    for (final vp in viewports) {
      testWidgets(
        'restores draft, submits query with loading + citations, persists DB, and New Chat resets (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          final store = InMemoryKeyValueStore();
          final seedDb = PromptDatabaseService(
            store: store,
            firestoreProvider: () => null,
            defaultUserId: 'citizen@wakil.np',
          );
          await seedDb.saveDraft('Restored legal draft');

          final completer = Completer<PromptRagReply>();
          final service = PromptBackendService(
            databaseService: seedDb,
            userId: 'citizen@wakil.np',
            initialChatId: 'chat_e2e_1',
            transport: (query, language, modality, history) {
              return completer.future;
            },
          );
          addTearDown(service.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.np',
                onSignOut: () {},
                promptBackendService: service,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Draft restored into FloatingPromptBar's single TextField
          final promptField = tester.widget<TextField>(find.byType(TextField));
          expect(promptField.controller?.text, 'Restored legal draft');
          expect(find.text('Namaste, User'), findsOneWidget);

          // Enter a Nepglish query and submit via Send button
          const query = 'Gharbahal dafa 391 ra dharauti barema kanun ke chha?';
          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            query,
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pump();

          // Loading bubble and user bubble appear while request is in flight
          expect(
            find.byKey(const Key('us17_conversation_thread')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('us17_assistant_loading_bubble')),
            findsOneWidget,
          );
          expect(find.text(query), findsOneWidget);

          // Resolve backend RAG response with statutory citations
          completer.complete(
            PromptRagReply(
              answer:
                  'Landlords must refund security deposits under Muluki Civil Code Sec. 391.',
              language: 'EN',
              citations: const <String>[
                'Muluki Civil Code 2074, Sec. 391',
                'Muluki Civil Code 2074, Sec. 394',
              ],
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('us17_assistant_loading_bubble')),
            findsNothing,
          );
          expect(
            find.text(
              'Landlords must refund security deposits under Muluki Civil Code Sec. 391.',
            ),
            findsOneWidget,
          );
          expect(
            find.text('Muluki Civil Code 2074, Sec. 391'),
            findsOneWidget,
          );
          expect(
            find.text('Muluki Civil Code 2074, Sec. 394'),
            findsOneWidget,
          );
          expect(promptField.controller?.text, isEmpty);

          // Verify DB persistence
          final persistedMessages = await seedDb.getMessages(
            'chat_e2e_1',
            userId: 'citizen@wakil.np',
          );
          expect(persistedMessages.length, 2);

          // Verify drawer shows Recent Inquiries
          await tester.tap(find.byTooltip('Workspace Menu'));
          await tester.pumpAndSettle();
          expect(find.text('RECENT INQUIRIES'), findsOneWidget);

          // Start New Chat from drawer button and verify clean reset
          await tester.tap(find.byKey(const Key('us17_drawer_new_chat_button')));
          await tester.pumpAndSettle();

          expect(find.text('Namaste, User'), findsOneWidget);
          expect(find.text('SUGGESTED TOPICS'), findsOneWidget);
          expect(
            find.byKey(const Key('us17_conversation_thread')),
            findsNothing,
          );
          expect(service.chatId, isNot('chat_e2e_1'));
          expect(service.messages, isEmpty);
        },
      );
    }

    testWidgets(
      'header New Chat button and Live Voice submission work end-to-end',
      (WidgetTester tester) async {
        configureViewport(tester, mobileViewport);

        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'voice@wakil.np',
        );
        final service = PromptBackendService(
          databaseService: db,
          userId: 'voice@wakil.np',
          transport: (query, language, modality, history) async {
            return PromptRagReply(
              answer: 'Live voice answer ($language / ${modality.wireValue})',
              language: language,
              citations: const <String>['Muluki Civil Code 2074, Sec. 386'],
            );
          },
        );
        addTearDown(service.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'voice@wakil.np',
              onSignOut: () {},
              promptBackendService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Submit spoken Nepali preset via Live Voice modal sheet
        await tester.tap(find.byKey(const Key('us17_live_voice_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('us17_live_voice_sheet')), findsOneWidget);

        await tester.tap(find.text('घरबहाल धरौटी नियम'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_live_voice_submit_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('us17_live_voice_sheet')), findsNothing);
        expect(find.text('VOICE'), findsOneWidget);
        expect(
          find.text('Live voice answer (NP / live_voice)'),
          findsOneWidget,
        );

        // Reset via header New Chat button
        await tester.tap(find.byKey(const Key('us17_new_chat_button')));
        await tester.pumpAndSettle();

        expect(find.text('Namaste, User'), findsOneWidget);
        expect(find.byKey(const Key('us17_conversation_thread')), findsNothing);
      },
    );
  });
}
