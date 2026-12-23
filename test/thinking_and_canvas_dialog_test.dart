import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/statutory_takeaway.dart';
import 'package:wakil_ai/services/chat_history_service.dart';
import 'package:wakil_ai/theme/wakil_theme.dart';
import 'package:wakil_ai/view/chat/widgets/legal_markdown_view.dart';
import 'package:wakil_ai/view/chat/widgets/statutory_takeaways_card.dart';
import 'package:wakil_ai/view/chat/widgets/thinking_disclosure.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  group('ThinkingDisclosure.extractDynamicHeading', () {
    test('uses latest bold heading while streaming, never static label', () {
      expect(
        ThinkingDisclosure.extractDynamicHeading(
          thinking:
              '**Searching Nepal statutes**\n\nChecking Muluki Civil Code.\n\n**Verifying Section 386 amendments:**\n\nLooking for 2081 updates.',
          toolSteps: const ['Searching NKP precedents'],
          isStreaming: true,
          isNepali: false,
        ),
        'Verifying Section 386 amendments',
      );
    });

    test('falls back to latest tool step before thought text arrives', () {
      expect(
        ThinkingDisclosure.extractDynamicHeading(
          thinking: '',
          toolSteps: const [
            'Searching Nepal statutes "house rent"',
            'Searching NKP precedents in background',
          ],
          isStreaming: true,
          isNepali: false,
        ),
        'Searching NKP precedents in background',
      );
    });

    test('completed heading is dynamic and includes elapsed duration', () {
      final heading = ThinkingDisclosure.extractDynamicHeading(
        thinking:
            '**Investigating recent legal amendments**\n\nChecking Section 386.',
        toolSteps: const ['Searching Nepal statutes'],
        isStreaming: false,
        isNepali: false,
        elapsedSeconds: 4,
      );
      expect(
        heading,
        'Thought for 4s · Investigating recent legal amendments',
      );
      expect(heading, isNot(contains('Show thinking')));
    });

    test('summarizes tool steps when only steps exist', () {
      expect(
        ThinkingDisclosure.extractDynamicHeading(
          thinking: '',
          toolSteps: const ['Searched statutes', 'Searched NKP'],
          isStreaming: false,
          isNepali: false,
        ),
        '2 steps · Searched NKP',
      );
    });

    test('formats elapsed duration and cleans doubled quotes in step labels', () {
      expect(ThinkingDisclosure.formatDuration(0), '0s');
      expect(ThinkingDisclosure.formatDuration(14), '14s');
      expect(ThinkingDisclosure.formatDuration(64), '1m 4s');
      expect(ThinkingDisclosure.formatDuration(12, isNepali: true), '12 से.');
      expect(
        ThinkingDisclosure.cleanStepLabel(
          'Searching legal web ""Muluki Civil Code" amendment"',
        ),
        'Searching legal web "Muluki Civil Code" amendment"',
      );
    });
  });

  test('ChatHistoryService.ensureThread persists immediately with prompt title', () async {
    final svc = ChatHistoryService.localFallback();
    final id = svc.generateChatId();
    final created = await svc.ensureThread(
      'u1',
      threadId: id,
      initialTitle: 'What is the notice period for house rent eviction?',
      lastMessage: 'What is the notice period for house rent eviction?',
      language: 'EN',
    );
    expect(created.id, id);
    expect(created.title, contains('notice period'));
    final threads = await svc.loadThreads('u1');
    expect(threads.map((t) => t.id), contains(id));

    // Calling ensureThread again must not clobber a renamed title.
    await svc.renameThread('u1', id, 'House Rent Eviction');
    final existing = await svc.ensureThread(
      'u1',
      threadId: id,
      initialTitle: 'Should not overwrite',
    );
    expect(existing.title, 'House Rent Eviction');

    // appendTurn targeting the explicit threadId keeps messages isolated.
    final res = await svc.appendTurn(
      'u1',
      id,
      'What is the notice period?',
      assistantResponse: '35 days prior written notice.',
      citations: const ['Muluki Civil Code 2074, Sec. 394'],
    );
    expect(res.thread.id, id);
    expect(res.thread.title, 'House Rent Eviction');
    final msgs = await svc.loadMessages('u1', id);
    expect(msgs.length, 2);
    expect(msgs.last.content, contains('35 days'));
  });

  testWidgets(
    'StatutoryTakeawaysSection strips stray backticks and formats inline blockquotes',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: WakilTheme.light(),
          home: Scaffold(
            body: StatutoryTakeawaysSection(
              messageId: 'm1',
              takeaways: <StatutoryTakeaway>[
                StatutoryTakeaway.numbered(
                  index: 1,
                  title: 'Exemption',
                  summary:
                      'Lower-value leases are exempt: > "Not necessary in writing if rent does not exceed twenty thousand rupees." `` (Written terms are still wise.)',
                  citation: 'Muluki Civil Code 2074, Sec. 386',
                ),
                StatutoryTakeaway.numbered(
                  index: 2,
                  title: 'What counts as a house',
                  summary: 'Any room or storey occupied by it ``.',
                  citation: 'Muluki Civil Code 2074, Sec. 383',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('``'), findsNothing);
      expect(find.textContaining('> "'), findsNothing);
      expect(find.textContaining('occupied by it.'), findsOneWidget);
      expect(find.textContaining('Not necessary in writing'), findsOneWidget);
    },
  );

  testWidgets(
    'ThinkingDisclosure updates heading dynamically, expands, reveals tokens, and auto-scrolls',
    (tester) async {
      var thinking = '**Reading Muluki Civil Code**\n\nChecking section 386. ';
      var isStreaming = true;
      late StateSetter updateParent;

      await tester.pumpWidget(
        MaterialApp(
          theme: WakilTheme.light(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: StatefulBuilder(
                builder: (context, setState) {
                  updateParent = setState;
                  return ThinkingDisclosure(
                    thinking: thinking,
                    toolSteps: const ['Searching Nepal statutes "house rent"'],
                    isStreaming: isStreaming,
                    isNepali: false,
                  );
                },
              ),
            ),
          ),
        ),
      );

      expect(find.text('Reading Muluki Civil Code'), findsOneWidget);
      expect(find.text('Show thinking'), findsNothing);

      await tester.tap(find.byKey(const Key('thinking_disclosure_toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(
        find.byKey(const Key('thinking_disclosure_scroll')),
        findsOneWidget,
      );

      final extra =
          '\n\n**Checking NKP precedents**\n\n'
          '${List.generate(24, (i) => 'Line $i: verifying Supreme Court interpretation of written rent agreements.').join(' ')}';
      updateParent(() {
        thinking = thinking + extra;
      });
      await tester.pump();
      for (var i = 0; i < 48; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      expect(find.byKey(const Key('thinking_elapsed_badge')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('thinking_disclosure_toggle')),
          matching: find.text('Checking NKP precedents'),
        ),
        findsOneWidget,
      );

      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      final scrollView = tester.widget<SingleChildScrollView>(
        find.byKey(const Key('thinking_disclosure_scroll')),
      );
      final controller = scrollView.controller!;
      expect(controller.hasClients, isTrue);
      expect(controller.position.maxScrollExtent, greaterThan(0));
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, 2.0),
      );

      final prevOffset = controller.offset;
      await tester.drag(
        find.byKey(const Key('thinking_disclosure_scroll')),
        const Offset(0, 120),
      );
      await tester.pump();
      expect(controller.offset, lessThan(prevOffset));
      final pausedOffset = controller.offset;
      updateParent(() {
        thinking =
            '$thinking Additional streamed verification note for Section 387.';
      });
      await tester.pump();
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(controller.offset, closeTo(pausedOffset, 2.0));

      updateParent(() {
        isStreaming = false;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.descendant(
          of: find.byKey(const Key('thinking_disclosure_toggle')),
          matching: find.textContaining('Checking NKP precedents'),
        ),
        findsOneWidget,
      );
      expect(find.text('Show thinking'), findsNothing);
    },
  );

  testWidgets(
    'New chat appears instantly and mid-stream chat switch isolates replies',
    (tester) async {
      final completer =
          Completer<({String answer, List<String> citations, String language})>();
      final svc = ChatHistoryService.localFallback(
        operationTimeout: const Duration(seconds: 15),
        queryResponder: ({required query, required history, required language}) {
          return completer.future;
        },
      );
      final chat2 = await svc.appendTurn(
        'user_test',
        'chat_two',
        'Existing chat 2 question',
        assistantResponse: 'Existing chat 2 answer.',
        language: 'EN',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: WakilTheme.light(),
          home: MainWorkspaceScreen(
            userId: 'user_test',
            chatHistoryService: svc,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('us17_prompt_text_field')),
        'Chat 1 eviction question',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('us17_send_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Consulting Nepalese statutes...'), findsNothing);
      expect(find.text('Thinking...'), findsOneWidget);

      final scaffoldState = tester.firstState<ScaffoldState>(
        find.byType(Scaffold),
      );
      scaffoldState.openDrawer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Chat 1 eviction question'), findsWidgets);

      await tester.tap(find.byKey(Key('chat_thread_tile_${chat2.thread.id}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Existing chat 2 answer.'), findsOneWidget);
      expect(find.text('Thinking...'), findsNothing);

      completer.complete((
        answer: 'Chat 1 isolated 35-day reply.',
        citations: const ['Muluki Civil Code 2074, Sec. 394'],
        language: 'EN',
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Existing chat 2 answer.'), findsOneWidget);
      expect(find.text('Chat 1 isolated 35-day reply.'), findsNothing);

      final chat2Msgs = await svc.loadMessages('user_test', chat2.thread.id);
      expect(chat2Msgs.length, 2);
      expect(chat2Msgs.any((m) => m.content.contains('35-day')), isFalse);

      final allThreads = await svc.loadThreads('user_test');
      final chat1Thread = allThreads.firstWhere(
        (t) => t.id != chat2.thread.id,
      );
      final chat1Msgs = await svc.loadMessages('user_test', chat1Thread.id);
      expect(chat1Msgs.any((m) => m.content.contains('35-day')), isTrue);

      scaffoldState.openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('chat_thread_tile_${chat1Thread.id}')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Chat 1 isolated 35-day reply.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Multi-section markdown keeps headings, bullets, and pill citations in order',
    (tester) async {
      const rawAnswer = '''Under the Companies Act, 2063, any person may incorporate `[कम्पनी ऐन २०६३, Sec. 3]`.

## Core Incorporation Rules

1. **Types of Companies**: Private or public.
2. **Shareholder Limits**: Up to 101 in private.

## Step-by-Step Registration Procedure

- **Step 1 — Name Approval**: Apply electronically `[कम्पनी ऐन २०६३, Sec. 4]`.
- **Step 2 — Filing**: Upload MOA and AOA.

## Grounds for Refusal

- Identical or confusingly similar name `[कम्पनी ऐन २०६३, Sec. 6]`.

This is general legal information, not formal legal advice.''';

      final split = StatutoryTakeawayParser.splitContent(rawAnswer);
      expect(split.takeaways, isEmpty);
      expect(split.leadSummary, contains('## Step-by-Step Registration Procedure'));
      expect(split.leadSummary, contains('\n- **Step 1'));

      await tester.pumpWidget(
        MaterialApp(
          theme: WakilTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: LegalMarkdownView(markdown: split.leadSummary),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Raw heading markers must never appear in rendered output.
      expect(find.textContaining('## '), findsNothing);
      expect(find.text('Core Incorporation Rules'), findsOneWidget);
      expect(find.text('Step-by-Step Registration Procedure'), findsOneWidget);
      expect(find.text('Grounds for Refusal'), findsOneWidget);
      // Backtick-wrapped citation renders as a clean pill without outer brackets.
      expect(find.text('कम्पनी ऐन २०६३, Sec. 3'), findsOneWidget);
      expect(find.text('[कम्पनी ऐन २०६३, Sec. 3]'), findsNothing);
    },
  );

  testWidgets(
    'Create in Canvas dialog has zero overflow on compact screen with keyboard open',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
      };
      addTearDown(() => FlutterError.onError = oldHandler);

      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: WakilTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              viewInsets: EdgeInsets.only(bottom: 300),
            ),
            child: MainWorkspaceScreen(
              chatHistoryService: ChatHistoryService.localFallback(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final plusFinder = find.byIcon(Icons.add_rounded);
      expect(plusFinder, findsWidgets);
      await tester.tap(plusFinder.first);
      await tester.pumpAndSettle();

      final createDocFinder = find.byKey(const Key('attach_option_canvas'));
      expect(createDocFinder, findsOneWidget);
      await tester.tap(createDocFinder);
      await tester.pumpAndSettle();
      expect(find.text('Create in Canvas'), findsOneWidget);
      expect(find.text('Browse official templates'), findsOneWidget);

      await tester.tap(find.text('Petition'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'Draft a formal writ petition under Article 133(2) of the Constitution of Nepal for unlawful detention.',
      );
      await tester.pumpAndSettle();

      final overflowErrors = errors
          .where((e) => e.exceptionAsString().contains('overflowed'))
          .toList();
      expect(overflowErrors, isEmpty, reason: overflowErrors.join('\n'));
    },
  );
}
