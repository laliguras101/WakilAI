import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/chat/widgets/statutory_takeaways_card.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewports = <({String label, Size size})>[
    (label: '390x844 mobile', size: Size(390, 844)),
    (label: '800x600 tablet', size: Size(800, 600)),
  ];

  void configureViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<void> scrollToAndExpectVisible(
    WidgetTester tester,
    Finder finder,
  ) async {
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  bool textSpanContainsBoldText(InlineSpan span, String target) {
    if (span is TextSpan) {
      final text = span.text ?? '';
      if (text.contains(target) && span.style?.fontWeight == FontWeight.w700) {
        return true;
      }
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          if (textSpanContainsBoldText(child, target)) {
            return true;
          }
        }
      }
    }
    return false;
  }

  group('US-25 Widget — Figma 29:238 Active Chat & Numbered Sub-Cards', () {
    for (final vp in viewports) {
      testWidgets(
        'renders active session pill, header, 01/02/03 sub-cards, highlight tags, bold formatting, disclaimer, and live EN/ने toggle (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          final store = InMemoryKeyValueStore();
          final db = PromptDatabaseService(
            store: store,
            firestoreProvider: () => null,
            defaultUserId: 'uid_us25_widget_${vp.size.width.toInt()}',
          );

          const structuredAnswer = '''
Under the **Muluki Civil Code 2074**, residential tenancy agreements follow three statutory mandates:

01. **Written Lease**: Monthly rent exceeding NPR 20,000 requires a written agreement [Muluki Civil Code 2074, Sec. 386].
02. **Advance Notice**: Landlords must serve a 35-day notice in writing before eviction [Muluki Civil Code 2074, Sec. 394].
03. **Cure Opportunity**: Tenants receive a 15-day cure window to pay overdue rent before termination [Muluki Civil Code 2074, Sec. 394].

Note: This summary is **general statutory guidance** under Nepalese law, not formal legal advocacy.
''';

          final backend = PromptBackendService(
            databaseService: db,
            userId: 'uid_us25_widget_${vp.size.width.toInt()}',
            initialChatId: 'chat_us25_widget_${vp.size.width.toInt()}',
            transport: (query, language, modality, history) async {
              return PromptRagReply(
                answer: structuredAnswer,
                language: language,
                citations: const <String>[
                  'Muluki Civil Code 2074, Sec. 386',
                  'Muluki Civil Code 2074, Sec. 394',
                ],
                takeaways: const <StatutoryTakeaway>[
                  StatutoryTakeaway(
                    index: 1,
                    code: '01',
                    title: 'Written Lease',
                    summary:
                        'Monthly rent exceeding NPR 20,000 requires a written agreement.',
                    citation: 'Muluki Civil Code 2074, Sec. 386',
                    highlightTag: 'NPR 20,000',
                  ),
                  StatutoryTakeaway(
                    index: 2,
                    code: '02',
                    title: 'Advance Notice',
                    summary:
                        'Landlords must serve a 35-day notice in writing before eviction.',
                    citation: 'Muluki Civil Code 2074, Sec. 394',
                    highlightTag: '35-day notice',
                  ),
                  StatutoryTakeaway(
                    index: 3,
                    code: '03',
                    title: 'Cure Opportunity',
                    summary:
                        'Tenants receive a 15-day cure window to pay overdue rent before termination.',
                    citation: 'Muluki Civil Code 2074, Sec. 394',
                    highlightTag: '15-day cure window',
                  ),
                ],
              );
            },
          );
          addTearDown(backend.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.np',
                userId: 'uid_us25_widget_${vp.size.width.toInt()}',
                promptBackendService: backend,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            'What are house rent rules in Nepal?',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(backend.messages.length, 2);
          final assistantId = backend.messages[1].id;

          // Session context pill & Figma assistant header
          final contextPill = find.byKey(
            const Key('active_session_context_pill'),
          );
          expect(contextPill, findsOneWidget);
          expect(
            find.descendant(
              of: contextPill,
              matching: find.text('NEPAL LAW SESSION • VERIFIED'),
            ),
            findsOneWidget,
          );
          expect(find.text('Wakil AI'), findsOneWidget);
          expect(find.text('Nepali Law V2.4'), findsOneWidget);

          // Numbered statutory takeaways header & count chip
          final sectionFinder = find.byKey(
            Key('statutory_takeaways_section_$assistantId'),
          );
          await scrollToAndExpectVisible(tester, sectionFinder);
          expect(find.text('KEY STATUTORY TAKEAWAYS'), findsOneWidget);

          final countFinder = find.byKey(
            Key('statutory_takeaways_count_$assistantId'),
          );
          expect(countFinder, findsOneWidget);
          expect(
            find.descendant(of: countFinder, matching: find.text('03')),
            findsOneWidget,
          );

          // Sub-cards 1/2/3, zero-padded badges 01/02/03, highlight tags, and citations
          final expectedItems = <({
            int index,
            String code,
            String title,
            String highlightTag,
            String citation,
          })>[
            (
              index: 1,
              code: '01',
              title: 'Written Lease',
              highlightTag: 'NPR 20,000',
              citation: 'Muluki Civil Code 2074, Sec. 386',
            ),
            (
              index: 2,
              code: '02',
              title: 'Advance Notice',
              highlightTag: '35-day notice',
              citation: 'Muluki Civil Code 2074, Sec. 394',
            ),
            (
              index: 3,
              code: '03',
              title: 'Cure Opportunity',
              highlightTag: '15-day cure window',
              citation: 'Muluki Civil Code 2074, Sec. 394',
            ),
          ];

          for (final item in expectedItems) {
            final cardFinder = find.byKey(
              Key('statutory_takeaway_card_${assistantId}_${item.index}'),
            );
            await scrollToAndExpectVisible(tester, cardFinder);

            final codeFinder = find.byKey(
              Key('statutory_takeaway_code_${assistantId}_${item.code}'),
            );
            expect(codeFinder, findsOneWidget);
            expect(
              find.descendant(of: codeFinder, matching: find.text(item.code)),
              findsOneWidget,
            );

            expect(
              find.descendant(
                of: cardFinder,
                matching: find.text(item.title),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: cardFinder,
                matching: find.text(item.highlightTag),
              ),
              findsOneWidget,
            );

            final citationFinder = find.byKey(
              Key('statutory_takeaway_citation_${assistantId}_${item.index}'),
            );
            expect(citationFinder, findsOneWidget);
            expect(
              find.descendant(
                of: citationFinder,
                matching: find.text(item.citation),
              ),
              findsOneWidget,
            );
          }

          // Inline bold formatting rendered via Text.rich without raw `**` asterisks
          expect(
            find.textContaining('**', skipOffstage: false),
            findsNothing,
          );
          final assistantBubbleFinder = find.byKey(
            Key('us17_assistant_message_$assistantId'),
          );
          final richTextsInBubble = tester.widgetList<Text>(
            find.descendant(
              of: assistantBubbleFinder,
              matching: find.byType(Text, skipOffstage: false),
              skipOffstage: false,
            ),
          );
          expect(
            richTextsInBubble.any(
              (t) =>
                  t.textSpan != null &&
                  textSpanContainsBoldText(
                    t.textSpan!,
                    'Muluki Civil Code 2074',
                  ),
            ),
            isTrue,
          );
          expect(
            richTextsInBubble.any(
              (t) =>
                  t.textSpan != null &&
                  textSpanContainsBoldText(
                    t.textSpan!,
                    'general statutory guidance',
                  ),
            ),
            isTrue,
          );

          // Secondary disclaimer callout card
          final disclaimerFinder = find.byKey(
            Key('statutory_disclaimer_card_$assistantId'),
          );
          await scrollToAndExpectVisible(tester, disclaimerFinder);
          expect(
            find.descendant(
              of: disclaimerFinder,
              matching: find.text('SECONDARY STATUTORY CONTEXT'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: disclaimerFinder,
              matching: find.textContaining('not formal legal advocacy'),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // Toggle EN -> ने in slide-out drawer while active chat is open
          await tester.tap(find.byKey(const Key('workspace_menu_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('lang_option_np')));
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(Drawer))).pop();
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.descendant(
              of: contextPill,
              matching: find.text('नेपाली कानुन • प्रमाणित सत्र'),
            ),
            findsOneWidget,
          );
          expect(find.text('वकिल एआई'), findsOneWidget);
          expect(find.text('नेपाली कानुन'), findsOneWidget);

          await scrollToAndExpectVisible(tester, sectionFinder);
          expect(find.text('मुख्य कानुनी बुँदाहरू'), findsOneWidget);

          await scrollToAndExpectVisible(tester, disclaimerFinder);
          expect(find.text('द्वितीयक कानुनी सन्दर्भ'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Toggle back to EN and confirm labels revert cleanly
          await tester.tap(find.byKey(const Key('workspace_menu_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('lang_option_en')));
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(Drawer))).pop();
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: contextPill,
              matching: find.text('NEPAL LAW SESSION • VERIFIED'),
            ),
            findsOneWidget,
          );
          expect(find.text('Wakil AI'), findsOneWidget);
          await scrollToAndExpectVisible(tester, sectionFinder);
          expect(find.text('KEY STATUTORY TAKEAWAYS'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'FloatingPromptBar offline failure shows an error notice, restores the draft, and fabricates no reply (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          final db = PromptDatabaseService(
            store: InMemoryKeyValueStore(),
            firestoreProvider: () => null,
            defaultUserId: 'uid_offline_fb_${vp.size.width.toInt()}',
          );
          final backend = PromptBackendService(
            databaseService: db,
            userId: 'uid_offline_fb_${vp.size.width.toInt()}',
            transport: (_, _, _, _) async {
              throw StateError('FastAPI offline');
            },
          );
          addTearDown(backend.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'offline@wakil.np',
                userId: 'uid_offline_fb_${vp.size.width.toInt()}',
                promptBackendService: backend,
              ),
            ),
          );
          await tester.pumpAndSettle();

          const query =
              'Explain residential tenancy deposit refund and notice period';
          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            query,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(backend.lastReply, isNull);
          expect(backend.messages, isEmpty);
          expect(backend.lastError, isNotNull);
          expect(backend.draft, query);
          expect(
            find.byKey(const Key('us17_prompt_error_text')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('statutory_takeaways_section_missing')),
            findsNothing,
          );
          expect(find.textContaining('35-day notice'), findsNothing);
          expect(find.textContaining('NPR 20,000'), findsNothing);
          final field = tester.widget<TextField>(
            find.byKey(const Key('us17_prompt_text_field')),
          );
          expect(field.controller?.text, query);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'ChatHistoryService prompt submission AND reloaded saved thread render numbered 01/02/03 sub-cards (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          final sharedStore = InMemoryKeyValueStore();
          const tenancyAnswer =
              '**Residential Tenancy & House Rent (Gharbahal) under Nepal Law**:\n'
              '01. **Written Agreement**: Leases exceeding NPR 20,000/month require a written contract [Muluki Civil Code 2074, Sec. 386].\n'
              '02. **Rent & Security Deposit**: Tenants must pay agreed rent on time; landlords must refund deposits after lawful handover [Muluki Civil Code 2074, Sec. 391].\n'
              '03. **35-Day Notice**: Early termination requires prior 35-day written notice [Muluki Civil Code 2074, Sec. 394].';
          ChatQueryResponder tenancyResponder = ({
            required query,
            required history,
            required language,
          }) async {
            return (
              answer: tenancyAnswer,
              citations: const <String>['Muluki Civil Code 2074, Sec. 386'],
              language: 'EN',
            );
          };
          final chatService1 = ChatHistoryService.localFallback(
            localStore: sharedStore,
            queryResponder: tenancyResponder,
          );
          const uid = 'uid_reload_us25';

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'reload@wakil.np',
                userId: uid,
                chatHistoryService: chatService1,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Submit query through FloatingPromptBar -> ChatHistoryService offline fallback
          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            'Analyze residential house rent and deposit rules in Nepal',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);

          final threads = await chatService1.loadThreads(uid);
          expect(threads.length, 1);
          final savedThread = threads.first;
          final savedMsgs = await chatService1.loadMessages(uid, savedThread.id);
          expect(savedMsgs.length, 2);
          final assistantId = savedMsgs[1].id;

          expect(
            find.byKey(const Key('active_session_context_pill')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('chat_assistant_message_$assistantId')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('statutory_takeaways_section_$assistantId')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('statutory_takeaway_code_${assistantId}_01')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('statutory_takeaway_code_${assistantId}_02')),
            findsOneWidget,
          );
          await scrollToAndExpectVisible(
            tester,
            find.byKey(Key('statutory_takeaway_code_${assistantId}_03')),
          );
          expect(
            find.byKey(Key('statutory_takeaway_citation_${assistantId}_1')),
            findsOneWidget,
          );
          expect(
            find.textContaining('**', skipOffstage: false),
            findsNothing,
          );
          expect(tester.takeException(), isNull);

          // Reload a brand-new MainWorkspaceScreen backed by fresh ChatHistoryService & same store
          final chatService2 = ChatHistoryService.localFallback(
            localStore: sharedStore,
            queryResponder: tenancyResponder,
          );
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('reloaded_us25_${vp.size.width.toInt()}'),
              home: MainWorkspaceScreen(
                userIdentifier: 'reload@wakil.np',
                userId: uid,
                chatHistoryService: chatService2,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('workspace_menu_button')));
          await tester.pumpAndSettle();

          final threadTile = find.byKey(
            Key('chat_thread_tile_${savedThread.id}'),
          );
          expect(threadTile, findsOneWidget);
          await tester.tap(threadTile);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(Key('chat_assistant_message_$assistantId')),
            findsOneWidget,
          );
          final reloadedSection = find.byKey(
            Key('statutory_takeaways_section_$assistantId'),
          );
          await scrollToAndExpectVisible(tester, reloadedSection);

          final reloadedCount = find.byKey(
            Key('statutory_takeaways_count_$assistantId'),
          );
          expect(
            find.descendant(of: reloadedCount, matching: find.text('03')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('statutory_takeaway_code_${assistantId}_01')),
            findsOneWidget,
          );
          expect(
            find.byKey(Key('statutory_takeaway_code_${assistantId}_02')),
            findsOneWidget,
          );
          await scrollToAndExpectVisible(
            tester,
            find.byKey(Key('statutory_takeaway_code_${assistantId}_03')),
          );
          expect(
            find.descendant(
              of: find.byKey(Key('statutory_takeaway_card_${assistantId}_1')),
              matching: find.text('NPR 20,000'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(Key('statutory_takeaway_card_${assistantId}_3')),
              matching: find.text('35-day notice'),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'StatutoryTakeawaysSection directly renders inline bold summary text without raw asterisks',
      (WidgetTester tester) async {
        configureViewport(tester, const Size(390, 844));
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: StatutoryTakeawaysSection(
                  messageId: 'direct_bold_check',
                  takeaways: <StatutoryTakeaway>[
                    StatutoryTakeaway(
                      index: 1,
                      code: '01',
                      title: 'Written Lease',
                      summary:
                          'Rent above **NPR 20,000** requires a **written contract**.',
                      citation: 'Muluki Civil Code 2074, Sec. 386',
                      highlightTag: 'NPR 20,000',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.textContaining('**'), findsNothing);
        expect(find.textContaining('written contract'), findsOneWidget);

        final texts = tester.widgetList<Text>(find.byType(Text));
        expect(
          texts.any(
            (t) =>
                t.textSpan != null &&
                textSpanContainsBoldText(t.textSpan!, 'written contract'),
          ),
          isTrue,
        );
      },
    );
  });
}
