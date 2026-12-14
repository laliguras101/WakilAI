import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/chat_history_service.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/services/prompt_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/chat/widgets/statute_citation_bottom_sheet.dart';
import 'package:wakil_ai/view/chat/widgets/statutory_takeaways_card.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

const _precedentEn =
    'The Supreme Court held that rent may be increased only after written notice under Sec. 391.';
const _precedentNp =
    'सर्वोच्च अदालतले दफा ३९१ बमोजिम लिखित जानकारी पछि मात्र भाडा बढाउन सकिने ठहर गरेको छ।';
const _sectionNp =
    'दफा ३९१. भाडा वृद्धि: घरबहालमा रहहने अवधिको आधारमा दुई वर्ष बितेपछि मात्र लिखित जानकारी दिएर भाडा बढाउन सकिन्छ।';
const _sectionEn =
    'Section 391. Increase in house rent: rent may be increased only after two years with prior written notice to the tenant.';

StatuteCitationDetail _detailWithPrecedent() {
  return const StatuteCitationDetail(
    citationLabel: 'Muluki Civil Code 2074, Sec. 391',
    actName: 'Muluki Civil Code 2074',
    sectionNum: '391',
    sectionTitle: 'Section 391. Increase in house rent',
    textNp: _sectionNp,
    textEn: _sectionEn,
    precedentNotes: <SupremeCourtPrecedentNote>[
      SupremeCourtPrecedentNote(
        decisionNumber: 'NKP 2078 Decision #10245',
        benchType: 'Full Bench',
        summaryEn: _precedentEn,
        summaryNp: _precedentNp,
        citationLabel: 'NKP 2078 Decision #10245',
        linkedActName: 'Muluki Civil Code 2074',
        linkedSectionNum: '391',
      ),
    ],
  );
}

Widget _sheetHarness(
  StatuteCitationDetail detail, {
  bool isNepali = false,
  ValueChanged<String>? onCopyText,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            key: const Key('open_statute_sheet'),
            onPressed: () => showStatuteCitationBottomSheet(
              context,
              detail,
              isNepali: isNepali,
              onCopyText: onCopyText,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('open_statute_sheet')));
  await tester.pumpAndSettle();
  expect(
    find.byKey(const Key('statute_citation_bottom_sheet')),
    findsOneWidget,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sprint 5 - US-32 SupremeCourtPrecedentNote model', () {
    test('parses snake_case JSON and localizes summary with fallback', () {
      final note = SupremeCourtPrecedentNote.fromJson(<String, dynamic>{
        'decision_number': 'NKP 2078 Decision #10245',
        'bench_type': 'Full Bench',
        'summary_en': _precedentEn,
        'summary_np': _precedentNp,
        'linked_section_num': '391',
      });
      expect(note.decisionNumber, 'NKP 2078 Decision #10245');
      expect(note.benchType, 'Full Bench');
      expect(note.summaryFor(isNepali: false), _precedentEn);
      expect(note.summaryFor(isNepali: true), _precedentNp);
      expect(note.linkedSectionNum, '391');

      final enOnly = SupremeCourtPrecedentNote.fromJson(<String, dynamic>{
        'decisionNumber': 'NKP 2079 #7',
        'summaryEn': _precedentEn,
      });
      expect(enOnly.summaryFor(isNepali: true), _precedentEn);
    });

    test('toJson omits empty fields and round-trips equality', () {
      const note = SupremeCourtPrecedentNote(
        decisionNumber: 'NKP 2078 Decision #10245',
      );
      final json = note.toJson();
      expect(json.keys, <String>['decision_number']);
      final restored = SupremeCourtPrecedentNote.fromJson(json);
      expect(restored, note);
      expect(restored.hashCode, note.hashCode);
    });

    test('malformed entries degrade to empty notes instead of throwing', () {
      expect(SupremeCourtPrecedentNote.fromJson(null).isEmpty, isTrue);
      expect(SupremeCourtPrecedentNote.fromJson(42).isEmpty, isTrue);
      expect(
        SupremeCourtPrecedentNote.fromJson(<String, dynamic>{}).decisionNumber,
        '',
      );
    });
  });

  group('Sprint 5 - US-29/US-30/US-31 StatuteCitationDetail model', () {
    test('parses backend chunk JSON with nested precedent_notes', () {
      final detail = StatuteCitationDetail.fromJson(<String, dynamic>{
        'citation_label': 'Muluki Civil Code 2074, Sec. 391',
        'act_name': 'Muluki Civil Code 2074',
        'section_num': '391',
        'section_title': 'Section 391. Increase in house rent',
        'category': 'CODES',
        'text': 'raw chunk text',
        'text_np': _sectionNp,
        'text_en': _sectionEn,
        'precedent_notes': <Map<String, dynamic>>[
          <String, dynamic>{
            'decision_number': 'NKP 2078 Decision #10245',
            'bench_type': 'Full Bench',
            'summary_en': _precedentEn,
            'summary_np': _precedentNp,
          },
        ],
      });
      expect(detail.sectionNum, '391');
      expect(detail.textForTab(isNepali: true), _sectionNp);
      expect(detail.textForTab(isNepali: false), _sectionEn);
      expect(detail.hasPrecedentNotes, isTrue);
      expect(detail.precedentNotes.single.benchType, 'Full Bench');
    });

    test('tab text falls back EN->NP->raw without fabricating translation', () {
      const npOnly = StatuteCitationDetail(
        citationLabel: 'X',
        textNp: _sectionNp,
      );
      expect(npOnly.englishText, _sectionNp);
      const rawOnly = StatuteCitationDetail(
        citationLabel: 'X',
        text: 'raw body',
      );
      expect(rawOnly.nepaliText, 'raw body');
      expect(rawOnly.englishText, 'raw body');
    });

    test('fromCitationLabel parses act/section incl. Devanagari digits', () {
      final en = StatuteCitationDetail.fromCitationLabel(
        'Muluki Civil Code 2074, Sec. 391',
      );
      expect(en.actName, 'Muluki Civil Code 2074');
      expect(en.sectionNum, '391');
      expect(en.hasPrecedentNotes, isFalse);

      final np = StatuteCitationDetail.fromCitationLabel(
        'मुलुकी देवानी संहिता, दफा ३९१',
      );
      expect(np.sectionNum, '391');
    });

    test('resolveForLabel prefers exact, then section, then label-only', () {
      final details = <StatuteCitationDetail>[_detailWithPrecedent()];
      expect(
        StatuteCitationDetail.resolveForLabel(
          details,
          'Muluki Civil Code 2074, Sec. 391',
        ).hasPrecedentNotes,
        isTrue,
      );
      expect(
        StatuteCitationDetail.resolveForLabel(
          details,
          'Other Act, Sec. 391',
        ).citationLabel,
        'Muluki Civil Code 2074, Sec. 391',
      );
      final fallback = StatuteCitationDetail.resolveForLabel(
        details,
        'Muluki Civil Code 2074, Sec. 999',
      );
      expect(fallback.citationLabel, 'Muluki Civil Code 2074, Sec. 999');
      expect(fallback.hasPrecedentNotes, isFalse);
    });

    test('parseStatuteCitationDetails skips empty entries, keeps strings', () {
      final parsed = parseStatuteCitationDetails(<dynamic>[
        <String, dynamic>{},
        'Muluki Civil Code 2074, Sec. 391',
        42,
      ]);
      expect(parsed.length, 1);
      expect(parsed.single.sectionNum, '391');
      expect(parseStatuteCitationDetails(null), isEmpty);
    });

    test('detail toJson round-trips precedent notes', () {
      final detail = _detailWithPrecedent();
      final restored = StatuteCitationDetail.fromJson(detail.toJson());
      expect(restored, detail);
    });
  });

  group('Sprint 5 - US-32 plumbing contracts (regression-safe)', () {
    test('PromptRagReply keeps labels and retains citationDetails', () {
      final reply = PromptRagReply.fromChatResponseJson(<String, dynamic>{
        'answer': 'Rent rules.',
        'language': 'EN',
        'citations': <Map<String, dynamic>>[
          <String, dynamic>{
            'citation_label': 'Muluki Civil Code 2074, Sec. 391',
            'act_name': 'Muluki Civil Code 2074',
            'section_num': '391',
            'text_en': _sectionEn,
            'precedent_notes': <Map<String, dynamic>>[
              <String, dynamic>{
                'decision_number': 'NKP 2078 Decision #10245',
                'bench_type': 'Full Bench',
                'summary_en': _precedentEn,
              },
            ],
          },
        ],
      });
      expect(reply.citations, <String>['Muluki Civil Code 2074, Sec. 391']);
      expect(reply.citationDetails.single.hasPrecedentNotes, isTrue);
      expect(
        reply.copyWith(answer: 'Other').citationDetails,
        reply.citationDetails,
      );
    });

    test(
      'ChatMessage persists details locally, Firestore payload stays 9-field',
      () {
        final message = ChatMessage(
          id: 'msg_a1',
          userId: 'u1',
          chatId: 'c1',
          sender: 'ASSISTANT',
          content: 'answer',
          citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: DateTime.utc(2026, 12, 14),
          citationDetails: <StatuteCitationDetail>[_detailWithPrecedent()],
        );
        final firestore = message.toFirestoreCreate(useServerTimestamp: false);
        expect(firestore.length, 9);
        expect(firestore.containsKey('citationDetails'), isFalse);
        expect(firestore.containsKey('precedent_notes'), isFalse);

        final restored = ChatMessage.fromJson(message.toJson());
        expect(restored.citationDetails.single.hasPrecedentNotes, isTrue);
        expect(
          restored.citationDetails.single.precedentNotes.single.decisionNumber,
          'NKP 2078 Decision #10245',
        );
        expect(
          restored.copyWith(content: 'x').citationDetails,
          message.citationDetails,
        );
      },
    );

    test(
      'PromptMessageRecord persists details locally, Firestore map unchanged',
      () {
        final message = PromptMessageRecord(
          id: 'm1',
          userId: 'u1',
          chatId: 'c1',
          sender: 'ASSISTANT',
          content: 'answer',
          createdAt: DateTime.utc(2026, 12, 14),
          citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
          citationDetails: <StatuteCitationDetail>[_detailWithPrecedent()],
        );
        expect(
          message.toFirestoreMap().containsKey('citationDetails'),
          isFalse,
        );
        final restored = PromptMessageRecord.fromJson(message.toJson());
        expect(restored.citationDetails, message.citationDetails);
        expect(restored, message);
      },
    );

    test(
      'PromptBackendService transport reply surfaces details on message',
      () async {
        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'sprint5_user',
        );
        final service = PromptBackendService(
          databaseService: db,
          userId: 'sprint5_user',
          transport: (query, language, modality, history) async {
            return PromptRagReply(
              answer: '1. **35-Day Notice**: prior written notice required [Muluki Civil Code 2074, Sec. 391].',
              language: 'EN',
              citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
              citationDetails: <StatuteCitationDetail>[_detailWithPrecedent()],
            );
          },
        );
        addTearDown(service.dispose);

        final result = await service.submitPrompt('Can rent be increased?');
        expect(result, isNotNull);
        expect(result!.citationDetails.single.hasPrecedentNotes, isTrue);

        final persisted = await db.getMessages(
          service.chatId,
          userId: 'sprint5_user',
        );
        final assistant = persisted.last;
        expect(assistant.citationDetails.single.hasPrecedentNotes, isTrue);
        expect(
          assistant.citationDetails.single.precedentNotes.single.benchType,
          'Full Bench',
        );
      },
    );
  });

  group('Sprint 5 - US-30/US-31/US-32/US-33/US-35 Statute Sheet widgets', () {
    testWidgets('renders precedent decision, bench and EN summary', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StatuteCitationBottomSheet(detail: _detailWithPrecedent()),
        ),
      );
      expect(find.byKey(const Key('statute_precedent_note_0')), findsOneWidget);
      expect(find.text('NKP 2078 Decision #10245'), findsOneWidget);
      expect(find.textContaining('Full Bench'), findsOneWidget);
      expect(find.text(_precedentEn), findsOneWidget);
      expect(find.text('SUPREME COURT PRECEDENT NOTE'), findsOneWidget);
    });

    testWidgets('renders NP precedent summary and NP tab by default', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StatuteCitationBottomSheet(
            detail: _detailWithPrecedent(),
            isNepali: true,
          ),
        ),
      );
      expect(find.text(_precedentNp), findsOneWidget);
      expect(find.text('सर्वोच्च अदालतको नजिर टिप्पणी'), findsOneWidget);
      expect(find.text(_sectionNp), findsOneWidget);
    });

    testWidgets('hides precedent section when no precedent links', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatuteCitationBottomSheet(
            detail: StatuteCitationDetail(
              citationLabel: 'Muluki Civil Code 2074, Sec. 999',
              textEn: 'No precedent body.',
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('statute_precedent_note_0')), findsNothing);
      expect(find.textContaining('PRECEDENT NOTE'), findsNothing);
    });

    testWidgets('label-only detail shows empty body and disables copy', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatuteCitationBottomSheet(
            detail: StatuteCitationDetail(
              citationLabel: 'Muluki Civil Code 2074, Sec. 391',
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('statute_sheet_body_empty')), findsOneWidget);
      final button = tester.widget<ElevatedButton>(
        find.byKey(const Key('statute_sheet_copy_button')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('bilingual tabs switch body instantly', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StatuteCitationBottomSheet(detail: _detailWithPrecedent()),
        ),
      );
      expect(find.text(_sectionEn), findsOneWidget);
      await tester.tap(find.byKey(const Key('statute_tab_np')));
      await tester.pump();
      expect(find.text(_sectionNp), findsOneWidget);
      await tester.tap(find.byKey(const Key('statute_tab_en')));
      await tester.pump();
      expect(find.text(_sectionEn), findsOneWidget);
    });

    testWidgets('copy button sends active-tab text with attribution', (
      tester,
    ) async {
      String? copied;
      await tester.pumpWidget(
        MaterialApp(
          home: StatuteCitationBottomSheet(
            detail: _detailWithPrecedent(),
            onCopyText: (value) => copied = value,
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('statute_sheet_copy_button')));
      await tester.pump();
      expect(copied, contains(_sectionEn));
      expect(copied, contains('Muluki Civil Code 2074, Sec. 391'));
    });

    testWidgets('copy defaults to clipboard with toast', (tester) async {
      String? clipboardText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText =
                  (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatuteCitationBottomSheet(detail: _detailWithPrecedent()),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('statute_sheet_copy_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(clipboardText, contains(_sectionEn));
      expect(find.text('Statute text copied'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('close button dismisses sheet (US-35)', (tester) async {
      await tester.pumpWidget(_sheetHarness(_detailWithPrecedent()));
      await _openSheet(tester);
      await tester.tap(find.byKey(const Key('statute_sheet_close_button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('statute_citation_bottom_sheet')),
        findsNothing,
      );
    });

    testWidgets('scrim tap dismisses sheet (US-35)', (tester) async {
      await tester.pumpWidget(_sheetHarness(_detailWithPrecedent()));
      await _openSheet(tester);
      await tester.tapAt(const Offset(16, 16));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('statute_citation_bottom_sheet')),
        findsNothing,
      );
    });

    testWidgets('drag down dismisses sheet (US-35)', (tester) async {
      await tester.pumpWidget(_sheetHarness(_detailWithPrecedent()));
      await _openSheet(tester);
      final sheetTopLeft = tester.getTopLeft(
        find.byKey(const Key('statute_citation_bottom_sheet')),
      );
      final sheetSize = tester.getSize(
        find.byKey(const Key('statute_citation_bottom_sheet')),
      );
      await tester.flingFrom(
        sheetTopLeft +
            Offset(sheetSize.width / 2, sheetTopLeft.dy > 40 ? 8 : 24),
        const Offset(0, 600),
        1200,
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 15),
      );
      expect(
        find.byKey(const Key('statute_citation_bottom_sheet')),
        findsNothing,
      );
    });

    testWidgets(
      'precedent visible without overflow at phone and tablet sizes',
      (tester) async {
        for (final size in <Size>[const Size(390, 844), const Size(800, 600)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          await tester.pumpWidget(_sheetHarness(_detailWithPrecedent()));
          await _openSheet(tester);
          expect(
            find.byKey(const Key('statute_precedent_note_0')),
            findsOneWidget,
            reason: 'precedent note at $size',
          );
          expect(tester.takeException(), isNull, reason: 'overflow at $size');
          await tester.tap(find.byKey(const Key('statute_sheet_close_button')));
          await tester.pumpAndSettle();
        }
      },
    );

    testWidgets('takeaway citation chip tap opens sheet with precedent', (
      tester,
    ) async {
      final details = <StatuteCitationDetail>[_detailWithPrecedent()];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => SingleChildScrollView(
                child: StatutoryTakeawaysSection(
                  messageId: 'm1',
                  takeaways: <StatutoryTakeaway>[
                    StatutoryTakeaway.numbered(
                      index: 1,
                      title: 'Notice',
                      summary: 'Prior written notice is required.',
                      citation: 'Muluki Civil Code 2074, Sec. 391',
                    ),
                  ],
                  onCitationTap: (label) {
                    unawaitedShow(context, label, details);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(
        find.byKey(const Key('statutory_takeaway_citation_m1_1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('statute_citation_bottom_sheet')),
        findsOneWidget,
      );
      expect(find.text('NKP 2078 Decision #10245'), findsOneWidget);
      expect(find.text(_precedentEn), findsOneWidget);
    });
  });

  group('Sprint 5 - US-32 workspace end-to-end (chip -> sheet)', () {
    testWidgets('tapping workspace citation chip shows precedent note', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final db = PromptDatabaseService(
        store: InMemoryKeyValueStore(),
        firestoreProvider: () => null,
        defaultUserId: 'sprint5_ui_user',
      );
      final backend = PromptBackendService(
        databaseService: db,
        userId: 'sprint5_ui_user',
        transport: (query, language, modality, history) async {
          return PromptRagReply(
            answer:
                'Under the Muluki Civil Code 2074:\n'
                '1. **35-Day Notice**: Prior written notice is required [Muluki Civil Code 2074, Sec. 391].',
            language: 'EN',
            citations: const <String>['Muluki Civil Code 2074, Sec. 391'],
            citationDetails: <StatuteCitationDetail>[_detailWithPrecedent()],
          );
        },
      );
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MainWorkspaceScreen(
            userIdentifier: 'citizen@wakil.gov.np',
            userId: 'sprint5_ui_user',
            promptBackendService: backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('us17_prompt_text_field')),
        'Can my landlord increase rent?',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('us17_send_button')));
      await tester.pumpAndSettle();

      final assistant = backend.messages.firstWhere(
        (m) => m.sender == 'ASSISTANT',
      );
      expect(assistant.citationDetails.single.hasPrecedentNotes, isTrue);

      await tester.tap(
        find.byKey(ValueKey<String>('us17_citation_${assistant.id}_0')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('statute_citation_bottom_sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('statute_precedent_note_0')), findsOneWidget);
      expect(find.text('NKP 2078 Decision #10245'), findsOneWidget);
      expect(find.textContaining('Full Bench'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Helper kept out of the widget tree for the chip-tap integration test.
void unawaitedShow(
  BuildContext context,
  String label,
  List<StatuteCitationDetail> details,
) {
  final detail = StatuteCitationDetail.resolveForLabel(details, label);
  showStatuteCitationBottomSheet(context, detail);
}
