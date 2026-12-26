import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/clarifying_choices.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/services/prompt_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/chat/widgets/clarifying_choices_card.dart';
import 'package:wakil_ai/view/chat/widgets/statute_citation_bottom_sheet.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  group('shouldShowOpenInCanvas', () {
    test('returns false for normal grounded eviction Q&A mentioning agreement/notice', () {
      const answer = '''
In Nepal, a landlord must provide advance written notice before evicting a tenant depending on the reason and the terms of the written rental agreement [Muluki Civil Code 2074, Sec. 385].

- **Tenant Disappearance**: If a tenant disappears without paying rent for three months or more, the landlord must follow a specific legal process involving the local ward office, which includes a 15-day public notice period before the house can be vacated [Muluki Civil Code 2074, Sec. 404].
- **Reasonable Notice**: Standard termination notices must comply with statutory timelines and cannot result in arbitrary lockout without following due process [Muluki Civil Code 2074, Sec. 400].

This is general legal information, not formal legal advice.
''';
      final show = MainWorkspaceScreen.shouldShowOpenInCanvas(
        hasCanvas: false,
        content: answer,
        citations: const <String>[
          'Muluki Civil Code 2074, Sec. 385',
          'Muluki Civil Code 2074, Sec. 400',
          'Muluki Civil Code 2074, Sec. 404',
        ],
        usedRag: true,
        usedNkp: true,
        nkpPrecedents: const <NkpPrecedentItem>[
          NkpPrecedentItem(
            decisionId: 'नि.नं. १०९२५',
            title: 'Test Precedent',
            url: 'https://nkp.gov.np/full_detail/10925/',
          ),
        ],
      );
      expect(show, isFalse);
    });

    test('returns true for genuine standalone legal notice draft with blanks', () {
      const draft = '''
## Formal Legal Notice for Termination of Lease

Subject: 35-Day Written Notice to Vacate Premises
Date: [Date in BS/AD]

Dear [Tenant Full Name],

I hereby give you formal written notice under Section 391 of the Muluki Civil Code 2074 to vacate the rented premises situated at [Property Address], Ward No. [Ward Number], within 35 days of receiving this notice. Failure to vacate may compel legal action before the competent District Court.

Sincerely,
[Landlord Full Name]
Signature: ____________________
''';
      final show = MainWorkspaceScreen.shouldShowOpenInCanvas(
        hasCanvas: false,
        content: draft,
        citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
        usedRag: true,
        usedNkp: false,
        nkpPrecedents: const <NkpPrecedentItem>[],
      );
      expect(show, isTrue);
    });

    test('returns false when inline Canvas card is already present', () {
      final draft = 'WHEREAS Party A and Party B agree... ' * 20;
      final show = MainWorkspaceScreen.shouldShowOpenInCanvas(
        hasCanvas: true,
        content: draft,
        citations: const <String>[],
        usedRag: false,
        usedNkp: false,
        nkpPrecedents: const <NkpPrecedentItem>[],
      );
      expect(show, isFalse);
    });
  });

  group('ClarifyingChoicesParser', () {
    test('parses explicit <wakil-choices> JSON block and strips raw markup', () {
      const raw = '''
Under the Muluki Civil Code 2074, eviction rules depend on your lease terms [Muluki Civil Code 2074, Sec. 385].

<wakil-choices>[{"question":"Do you have a written rental agreement?","options":["Yes, signed agreement","No, verbal only","Expired lease"]},{"question":"What reason did the landlord give?","options":["Personal use","Non-payment of rent","No reason given"]}]</wakil-choices>
''';
      final parsed = ClarifyingChoicesParser.parse(raw);
      expect(parsed.hasChoices, isTrue);
      expect(parsed.questions, hasLength(2));
      expect(parsed.questions[0].question, 'Do you have a written rental agreement?');
      expect(parsed.questions[0].options, hasLength(3));
      expect(parsed.cleanedText, isNot(contains('<wakil-choices>')));
      expect(parsed.cleanedText, contains('Muluki Civil Code 2074'));
    });

    test('hides unclosed <wakil-choices> while streaming', () {
      const raw = 'Answer prose.\n<wakil-choices>[{"question":"In prog';
      final parsed = ClarifyingChoicesParser.parse(raw);
      expect(parsed.isUnclosedStreaming, isTrue);
      expect(parsed.hasChoices, isFalse);
      expect(parsed.cleanedText, 'Answer prose.');
    });

    test('parses trailing numbered clarifying questions from eviction reply', () {
      const raw = '''
If a tenant disappears without paying rent for 3 months, a 15-day public notice applies [Muluki Civil Code 2074, Sec. 404].

If you are currently facing an eviction issue, it is helpful to know:

यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।

01. Is there a written rental agreement in place?
02. What is the specific reason the landlord has provided for the eviction?
''';
      final parsed = ClarifyingChoicesParser.parse(raw);
      expect(parsed.hasChoices, isTrue);
      expect(parsed.questions, hasLength(2));
      expect(parsed.questions[0].options, equals(const ['Yes', 'No', 'Not sure']));
      expect(parsed.questions[1].options, isEmpty);
      expect(parsed.cleanedText, isNot(contains('01. Is there')));
      expect(parsed.cleanedText, contains('यो सामान्य कानूनी जानकारी मात्र हो'));
    });
  });

  group('ClarifyingChoicesCard & MainWorkspaceScreen integration', () {
    testWidgets('supports selecting option, typing Other, and multi-question send', (tester) async {
      String? submitted;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: ClarifyingChoicesCard(
                messageId: 'm1',
                questions: const <ClarifyingQuestion>[
                  ClarifyingQuestion(
                    question: 'Do you have a written rental agreement?',
                    options: <String>['Yes', 'No'],
                  ),
                  ClarifyingQuestion(
                    question: 'What reason was given?',
                    options: <String>['Personal use', 'Unpaid rent'],
                  ),
                ],
                onSubmitReply: (value) => submitted = value,
              ),
            ),
          ),
        ),
      );

      expect(find.text('1 / 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('choice_opt_m1_0_0')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('choices_submit_m1')));
      await tester.pumpAndSettle();

      expect(find.text('2 / 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('choice_other_m1_1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('choice_other_input_m1_1')),
        'Landlord wants to renovate',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('choices_submit_m1')));
      await tester.pumpAndSettle();

      expect(
        submitted,
        'Do you have a written rental agreement? — Yes\n'
        'What reason was given? — Landlord wants to renovate',
      );
      expect(find.text('Reply sent'), findsOneWidget);
    });

    testWidgets(
      'STATUTORY SOURCES and NKP PRECEDENTS scroll horizontally and eviction Q&A hides Open in Canvas',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final sentQueries = <String>[];
        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'u_test',
        );
        final backend = PromptBackendService(
          userId: 'u_test',
          databaseService: db,
          transport: (query, lang, modality, history) async {
            sentQueries.add(query);
            return PromptRagReply(
              answer:
                  'In Nepal, the landlord notice rules depend on your written rental agreement and reason for eviction [Muluki Civil Code 2074, Sec. 385].\n\n'
                  'A 15-day public notice applies if a tenant disappears without paying rent for three months [Muluki Civil Code 2074, Sec. 404].\n\n'
                  'This is general legal information, not formal legal advice.\n\n'
                  '<wakil-choices>[{"question":"Is there a written rental agreement?","options":["Yes","No"]}]</wakil-choices>',
              language: 'EN',
              citations: <String>[
                'Muluki Civil Code 2074, Sec. 385',
                'Muluki Civil Code 2074, Sec. 386',
                'Muluki Civil Code 2074, Sec. 391',
                'Muluki Civil Code 2074, Sec. 400',
                'Muluki Civil Code 2074, Sec. 404',
              ],
              usedRag: true,
              usedNkp: true,
              nkpPrecedents: const <NkpPrecedentItem>[
                NkpPrecedentItem(
                  decisionId: 'नि.नं. ४११३',
                  title: 'Land possession dispute case',
                  url: 'https://nkp.gov.np/full_detail/4113/',
                ),
                NkpPrecedentItem(
                  decisionId: 'नि.नं. १०९२५',
                  title: 'Tenancy eviction precedent ruling',
                  url: 'https://nkp.gov.np/full_detail/10925/',
                ),
                NkpPrecedentItem(
                  decisionId: 'नि.नं. ११२००',
                  title: 'Notice period compliance case',
                  url: 'https://nkp.gov.np/full_detail/11200/',
                ),
              ],
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: 'u_test',
              promptBackendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await backend.submitPrompt('What is the landlord notice period?', 'EN');
        await tester.pumpAndSettle();

        final msgId = backend.messages.last.id;
        // Normal eviction Q&A must NOT show "Open in Canvas".
        expect(find.byKey(Key('action_canvas_$msgId')), findsNothing);

        // Sources row MUST scroll horizontally (not blocked by drawer overlay).
        final sourcesFinder = find.byKey(Key('statutory_sources_scroll_$msgId'));
        await tester.ensureVisible(sourcesFinder);
        await tester.pumpAndSettle();
        final sourcesState = tester.state<ScrollableState>(
          find.descendant(of: sourcesFinder, matching: find.byType(Scrollable)),
        );
        expect(sourcesState.position.maxScrollExtent, greaterThan(50));
        await tester.drag(sourcesFinder, const Offset(-200, 0));
        await tester.pumpAndSettle();
        expect(sourcesState.position.pixels, greaterThan(0));
        // Dragging right inside chip rail must scroll back, NOT open drawer.
        await tester.drag(sourcesFinder, const Offset(160, 0));
        await tester.pumpAndSettle();
        final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
        expect(scaffoldState.isDrawerOpen, isFalse);

        // NKP precedents row MUST scroll horizontally too.
        final nkpFinder = find.byKey(Key('nkp_precedents_scroll_$msgId'));
        await tester.ensureVisible(nkpFinder);
        await tester.pumpAndSettle();
        final nkpState = tester.state<ScrollableState>(
          find.descendant(of: nkpFinder, matching: find.byType(Scrollable)),
        );
        expect(nkpState.position.maxScrollExtent, greaterThan(50));
        await tester.drag(nkpFinder, const Offset(-200, 0));
        await tester.pumpAndSettle();
        expect(nkpState.position.pixels, greaterThan(0));

        // Interactive choice card renders and tapping Send submits user reply.
        final cardFinder = find.byKey(Key('clarifying_choices_card_$msgId'));
        await tester.ensureVisible(cardFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('choice_opt_${msgId}_0_0')));
        await tester.pump();
        await tester.tap(find.byKey(Key('choices_submit_$msgId')));
        await tester.pumpAndSettle();

        expect(sentQueries.length, 2);
        expect(sentQueries.last, 'Is there a written rental agreement? — Yes');
        // Allow background UserMemoryService discovery timer to settle.
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'inline NKP pill opens copyable sheet and right-swipe opens drawer only outside sources',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText =
                    (call.arguments as Map<dynamic, dynamic>)['text']
                        as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'u_test2',
        );
        final backend = PromptBackendService(
          userId: 'u_test2',
          databaseService: db,
          transport: (query, lang, modality, history) async {
            return PromptRagReply(
              answer:
                  'Under the Doctrine of Causation, criminal liability applies when death directly follows unlawful injury [NKP 2075 Decision #10076].\n\n'
                  'Under Muluki Criminal Code 2074, Sec. 177, intentional homicide carries life imprisonment [Muluki Criminal Code 2074, Sec. 177].',
              language: 'EN',
              citations: const <String>[
                'Muluki Criminal Code 2074, Sec. 177',
                'Muluki Criminal Code 2074, Sec. 178',
                'Muluki Criminal Code 2074, Sec. 179',
                'Muluki Criminal Code 2074, Sec. 180',
              ],
              usedRag: true,
              usedNkp: true,
              nkpPrecedents: const <NkpPrecedentItem>[
                NkpPrecedentItem(
                  decisionId: 'नि.नं. १००७६',
                  title: 'Causation in Homicide Case',
                  snippet: 'Death directly resulting from severe assault establishes homicide.',
                  url: 'https://nkp.gov.np/full_detail/10076/',
                ),
              ],
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: 'u_test2',
              promptBackendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await backend.submitPrompt('murder nkp precedent', 'EN');
        await tester.pumpAndSettle();

        final msgId = backend.messages.last.id;
        // Inline NKP pill renders with gavel icon and opens copyable sheet.
        final nkpPill = find.text('NKP 2075 Decision #10076');
        expect(nkpPill, findsOneWidget);
        await tester.tap(nkpPill);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('nkp_precedent_bottom_sheet')), findsOneWidget);
        expect(find.byType(SelectableText), findsWidgets);
        await tester.tap(find.byKey(const Key('nkp_sheet_copy_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(copiedText, contains('10076'));
        expect(copiedText, contains('Causation in Homicide Case'));
        // Dismiss sheet.
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();

        // Swiping RIGHT inside statutory sources scrolls chips and does NOT open drawer.
        final sourcesFinder = find.byKey(Key('statutory_sources_scroll_$msgId'));
        await tester.drag(sourcesFinder, const Offset(-180, 0));
        await tester.pumpAndSettle();
        await tester.drag(sourcesFinder, const Offset(150, 0));
        await tester.pumpAndSettle();
        final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
        expect(scaffoldState.isDrawerOpen, isFalse);

        // Swiping RIGHT on normal chat prose area DOES open the drawer.
        await tester.dragFrom(const Offset(180, 280), const Offset(220, 0));
        await tester.pumpAndSettle();
        expect(scaffoldState.isDrawerOpen, isTrue);

        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'empty nkpPrecedents still populates bottom NKP PRECEDENTS rail from inline citation and statute sheet hydrates live',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'u_test3',
        );
        final backend = PromptBackendService(
          userId: 'u_test3',
          databaseService: db,
          transport: (query, lang, modality, history) async {
            return PromptRagReply(
              answer:
                  'Causation governs homicide liability [NKP 2075 Decision #10076].\n\n'
                  'Intentional homicide carries life imprisonment [Muluki Criminal Code 2074, Sec. 177].',
              language: 'EN',
              citations: const <String>['Muluki Criminal Code 2074, Sec. 177'],
              usedRag: true,
              usedNkp: false,
              nkpPrecedents: const <NkpPrecedentItem>[],
            );
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: 'u_test3',
              promptBackendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await backend.submitPrompt('old reloaded murder chat', 'EN');
        await tester.pumpAndSettle();

        expect(find.text('NKP PRECEDENTS (1)'), findsOneWidget);
        expect(find.text('STATUTORY SOURCES (1)'), findsOneWidget);

        String? copied;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatuteCitationBottomSheet(
                detail: StatuteCitationDetail.fromCitationLabel(
                  'Muluki Criminal Code 2074, Sec. 177',
                ),
                onCopyText: (value) => copied = value,
                onLoadDetail: () async => const StatuteCitationDetail(
                  citationLabel: 'Muluki Criminal Code 2074, Sec. 177',
                  actName: 'Muluki Criminal Code 2074',
                  sectionNum: '177',
                  textEn: '177. Prohibition of homicide: No person shall intentionally cause death.',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Prohibition of homicide'), findsOneWidget);
        await tester.tap(find.byKey(const Key('statute_sheet_copy_button')));
        await tester.pump();
        expect(copied, contains('Prohibition of homicide'));
        expect(copied, contains('Muluki Criminal Code 2074, Sec. 177'));
      },
    );
  });
}
