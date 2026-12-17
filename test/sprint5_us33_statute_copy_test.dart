import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/chat_history_service.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/services/prompt_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/chat/widgets/statute_citation_bottom_sheet.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

const _sec391Np =
    'दफा ३९१. भाडा वृद्धि: घरबहालमा रहने अवधिको आधारमा दुई वर्ष बितेपछि मात्र लिखित सूचना दिएर भाडा बढाउन सकिन्छ।';
const _sec391En =
    'Section 391. Increase in house rent: rent may be increased only after two years with prior written notice to the tenant.';
const _sec391Citation = 'Muluki Civil Code 2074, Sec. 391';

StatuteCitationDetail _buildSec391Detail({
  String textNp = _sec391Np,
  String textEn = _sec391En,
  String text = '',
  String sectionTitle = 'Section 391. Increase in house rent',
}) {
  return StatuteCitationDetail(
    citationLabel: _sec391Citation,
    actName: 'Muluki Civil Code 2074',
    sectionNum: '391',
    sectionTitle: sectionTitle,
    chapter: 'Chapter 9 · House Rent',
    category: 'CODES',
    text: text,
    textNp: textNp,
    textEn: textEn,
  );
}

class _FakeHttpHeaders extends Fake implements HttpHeaders {
  @override
  ContentType? contentType;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _FakeHttpClientRequest extends Fake implements HttpClientRequest {
  @override
  final Uri uri;
  @override
  final String method;
  final Future<HttpClientResponse> Function(
    Uri uri,
    String method,
    HttpHeaders headers,
    String body,
  )
  _onClose;
  final List<int> _buffer = <int>[];

  @override
  Encoding encoding = utf8;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  _FakeHttpClientRequest(this.method, this.uri, this._onClose);

  @override
  void add(List<int> data) {
    _buffer.addAll(data);
  }

  @override
  void write(Object? object) {
    _buffer.addAll(encoding.encode(object?.toString() ?? ''));
  }

  @override
  Future<HttpClientResponse> close() {
    return _onClose(uri, method, headers, utf8.decode(_buffer));
  }
}

class _FakeHttpClientResponse extends Fake implements HttpClientResponse {
  @override
  final int statusCode;
  final String body;

  _FakeHttpClientResponse({required this.statusCode, required this.body});

  @override
  Stream<S> transform<S>(StreamTransformer<List<int>, S> streamTransformer) {
    return Stream<List<int>>.value(
      utf8.encode(body),
    ).transform(streamTransformer);
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(utf8.encode(body)).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class _FakeHttpClient extends Fake implements HttpClient {
  final Future<HttpClientResponse> Function(
    Uri uri,
    String method,
    HttpHeaders headers,
    String body,
  )
  _onPost;

  @override
  Duration? connectionTimeout;

  _FakeHttpClient(this._onPost);

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    return _FakeHttpClientRequest('POST', url, _onPost);
  }

  @override
  void close({bool force = false}) {}
}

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

  List<String> installClipboardSpy() {
    final copiedPayloads = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            final text = args['text'] as String?;
            if (text != null) {
              copiedPayloads.add(text);
            }
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    return copiedPayloads;
  }

  Widget sheetHarness(
    StatuteCitationDetail detail, {
    bool isNepali = false,
    bool initiallyCopied = false,
    ValueChanged<String>? onCopyText,
    void Function(String payload, bool isNepaliTab)? onCopyRecorded,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              key: const Key('open_us33_sheet'),
              onPressed: () => showStatuteCitationBottomSheet(
                context,
                detail,
                isNepali: isNepali,
                initiallyCopied: initiallyCopied,
                onCopyText: onCopyText,
                onCopyRecorded: onCopyRecorded,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('open_us33_sheet')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('statute_citation_bottom_sheet')),
      findsOneWidget,
    );
  }

  group('US-33 Unit — Verbatim Formatter & StatuteCopyRecord', () {
    test(
      'formatVerbatimCopyPayload formats EN/NP with attribution toggle and handles empty text',
      () {
        final detail = _buildSec391Detail();

        expect(detail.hasCopyableText, isTrue);
        expect(detail.hasCopyableTextForTab(isNepali: false), isTrue);
        expect(detail.hasCopyableTextForTab(isNepali: true), isTrue);

        expect(
          detail.formatVerbatimCopyPayload(isNepali: false),
          '$_sec391En\n— $_sec391Citation',
        );
        expect(
          detail.formatVerbatimCopyPayload(isNepali: true),
          '$_sec391Np\n— $_sec391Citation',
        );
        expect(
          detail.formatVerbatimCopyPayload(
            isNepali: false,
            includeAttribution: false,
          ),
          _sec391En,
        );
        expect(
          detail.formatVerbatimCopyPayload(
            isNepali: true,
            includeAttribution: false,
          ),
          _sec391Np,
        );

        const blankAttribution = StatuteCitationDetail(
          citationLabel: '   ',
          textEn: _sec391En,
        );
        expect(
          blankAttribution.formatVerbatimCopyPayload(isNepali: false),
          _sec391En,
        );

        const labelOnly = StatuteCitationDetail(
          citationLabel: _sec391Citation,
        );
        expect(labelOnly.hasCopyableText, isFalse);
        expect(labelOnly.hasCopyableTextForTab(isNepali: false), isFalse);
        expect(labelOnly.hasCopyableTextForTab(isNepali: true), isFalse);
        expect(labelOnly.formatVerbatimCopyPayload(isNepali: false), '');
        expect(labelOnly.formatVerbatimCopyPayload(isNepali: true), '');
      },
    );

    test(
      'StatuteCopyRecord supports camelCase/snake_case JSON round-trip, equality, and copyWith',
      () {
        final timestamp = DateTime.utc(2026, 12, 17, 10, 15, 30);
        final record = StatuteCopyRecord(
          id: 'copy_391_en',
          userId: 'uid_us33',
          messageId: 'msg_100',
          citationLabel: _sec391Citation,
          actName: 'Muluki Civil Code 2074',
          sectionNum: '391',
          language: 'english',
          copiedText: '$_sec391En\n— $_sec391Citation',
          copiedAt: timestamp,
        );
        expect(record.language, 'EN');

        final json = record.toJson();
        final restored = StatuteCopyRecord.fromJson(json);
        expect(restored, equals(record));
        expect(restored.hashCode, equals(record.hashCode));

        final snakeParsed = StatuteCopyRecord.fromJson(<String, dynamic>{
          'copy_id': 'copy_391_np',
          'user_id': 'uid_us33',
          'message_id': 'msg_101',
          'citation_label': _sec391Citation,
          'act_name': 'Muluki Civil Code 2074',
          'section_num': '391',
          'language': 'नेपाली',
          'formatted_copy_text': '$_sec391Np\n— $_sec391Citation',
          'copied_at': timestamp.toIso8601String(),
        });
        expect(snakeParsed.id, 'copy_391_np');
        expect(snakeParsed.language, 'NP');
        expect(snakeParsed.copiedText, '$_sec391Np\n— $_sec391Citation');

        final modified = record.copyWith(
          language: 'ne',
          copiedText: '$_sec391Np\n— $_sec391Citation',
        );
        expect(modified.language, 'NP');
        expect(modified.id, record.id);
        expect(modified, isNot(equals(record)));
        expect(StatuteCopyRecord.fromJson('invalid').citationLabel, '');
      },
    );
  });

  group('US-33 DB & Services — Local Audit Store & FastAPI Endpoint', () {
    test(
      'PromptDatabaseService deduplicates by id, orders newest first, and checks hasCopiedStatute',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_db_us33',
        );

        final t1 = DateTime.utc(2026, 12, 17, 9, 0, 0);
        final t2 = DateTime.utc(2026, 12, 17, 9, 5, 0);
        final t3 = DateTime.utc(2026, 12, 17, 9, 10, 0);

        await db.saveStatuteCopyRecord(
          StatuteCopyRecord(
            id: 'copy_1',
            citationLabel: 'Muluki Civil Code 2074, Sec. 386',
            actName: 'Muluki Civil Code 2074',
            sectionNum: '386',
            language: 'EN',
            copiedText: 'Section 386 body\n— Muluki Civil Code 2074, Sec. 386',
            copiedAt: t1,
          ),
        );
        await db.saveStatuteCopyRecord(
          StatuteCopyRecord(
            id: 'copy_2',
            citationLabel: _sec391Citation,
            actName: 'Muluki Civil Code 2074',
            sectionNum: '391',
            language: 'EN',
            copiedText: '$_sec391En\n— $_sec391Citation',
            copiedAt: t2,
          ),
        );
        // Re-save copy_1 with newer timestamp -> deduplicated & moved to top
        await db.saveStatuteCopyRecord(
          StatuteCopyRecord(
            id: 'copy_1',
            citationLabel: 'Muluki Civil Code 2074, Sec. 386',
            actName: 'Muluki Civil Code 2074',
            sectionNum: '386',
            language: 'NP',
            copiedText: 'दफा ३८६\n— Muluki Civil Code 2074, Sec. 386',
            copiedAt: t3,
          ),
        );
        // Empty copiedText must be ignored
        await db.saveStatuteCopyRecord(
          StatuteCopyRecord(
            id: 'copy_empty',
            citationLabel: _sec391Citation,
            copiedText: '   ',
            copiedAt: t3,
          ),
        );

        final recent = await db.loadRecentStatuteCopies();
        expect(recent.length, 2);
        expect(recent[0].id, 'copy_1');
        expect(recent[0].language, 'NP');
        expect(recent[1].id, 'copy_2');

        expect(
          await db.hasCopiedStatute('  muluki civil code 2074, sec. 391  '),
          isTrue,
        );
        expect(
          await db.hasCopiedStatute(_sec391Citation, language: 'EN'),
          isTrue,
        );
        expect(
          await db.hasCopiedStatute(_sec391Citation, language: 'NP'),
          isFalse,
        );
        expect(
          await db.hasCopiedStatute('Muluki Civil Code 2074, Sec. 999'),
          isFalse,
        );

        // Fresh DB instance over same store reloads persisted copies
        final dbReloaded = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_db_us33',
        );
        final reloaded = await dbReloaded.loadRecentStatuteCopies(limit: 1);
        expect(reloaded.length, 1);
        expect(reloaded.single.id, 'copy_1');
      },
    );

    test(
      'ChatHistoryService.recordStatuteCopy preserves 9-field Firestore ChatMessage contract',
      () async {
        final store = InMemoryKeyValueStore();
        final chatService = ChatHistoryService.localFallback(localStore: store);
        const uid = 'uid_chat_us33';

        final message = ChatMessage(
          id: 'msg_9field',
          userId: uid,
          chatId: 'chat_9field',
          sender: 'ASSISTANT',
          content: 'Notice is required [$_sec391Citation].',
          citations: const <String>[_sec391Citation],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: DateTime.utc(2026, 12, 17, 10, 0, 0),
        );
        expect(
          message.toFirestoreCreate(useServerTimestamp: false).keys.toSet(),
          equals(<String>{
            'userId',
            'chatId',
            'sender',
            'content',
            'citations',
            'hasCanvasDoc',
            'canvasDocId',
            'flagged',
            'createdAt',
          }),
        );

        final saved = await chatService.recordStatuteCopy(
          userId: uid,
          detail: _buildSec391Detail(),
          isNepali: true,
          messageId: message.id,
        );
        expect(saved, isNotNull);
        expect(saved!.language, 'NP');
        expect(saved.messageId, 'msg_9field');
        expect(saved.copiedText, '$_sec391Np\n— $_sec391Citation');

        expect(
          await chatService.hasCopiedStatute(
            uid,
            _sec391Citation,
            language: 'NP',
          ),
          isTrue,
        );
        final recent = await chatService.loadRecentStatuteCopies(uid);
        expect(recent.single.copiedText, '$_sec391Np\n— $_sec391Citation');

        final emptyResult = await chatService.recordStatuteCopy(
          userId: uid,
          detail: const StatuteCitationDetail(citationLabel: _sec391Citation),
          isNepali: false,
        );
        expect(emptyResult, isNull);
      },
    );

    test(
      'PromptBackendService.recordStatuteCopy calls /api/v1/rag/statute-copy when body absent and degrades cleanly offline',
      () async {
        final store = InMemoryKeyValueStore();
        final db = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: 'uid_http_us33',
        );
        Uri? requestedUri;
        Map<String, dynamic>? sentBody;

        final onlineBackend = PromptBackendService(
          databaseService: db,
          userId: 'uid_http_us33',
          baseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => _FakeHttpClient((uri, method, _, body) async {
            requestedUri = uri;
            sentBody = Map<String, dynamic>.from(jsonDecode(body) as Map);
            return _FakeHttpClientResponse(
              statusCode: HttpStatus.ok,
              body: jsonEncode(<String, dynamic>{
                'citation_label': _sec391Citation,
                'act_name': 'Muluki Civil Code 2074',
                'section_num': '391',
                'section_title': 'Section 391. Increase in house rent',
                'language': 'NP',
                'verbatim_text': _sec391Np,
                'formatted_copy_text': '$_sec391Np\n— $_sec391Citation',
              }),
            );
          }),
        );
        addTearDown(onlineBackend.dispose);

        // Label-only detail triggers HTTP enrichment from /api/v1/rag/statute-copy
        const labelOnly = StatuteCitationDetail(
          citationLabel: _sec391Citation,
          actName: 'Muluki Civil Code 2074',
          sectionNum: '391',
        );
        final enrichedRecord = await onlineBackend.recordStatuteCopy(
          labelOnly,
          isNepali: true,
          messageId: 'msg_http_1',
        );

        expect(
          requestedUri.toString(),
          'http://127.0.0.1:8000/api/v1/rag/statute-copy',
        );
        expect(sentBody?['language'], 'NP');
        expect(sentBody?['section_num'], '391');
        expect(sentBody?['include_attribution'], isTrue);
        expect(enrichedRecord, isNotNull);
        expect(enrichedRecord!.copiedText, '$_sec391Np\n— $_sec391Citation');
        expect(
          await onlineBackend.hasCopiedStatute(_sec391Citation, language: 'NP'),
          isTrue,
        );

        // Offline / failing HTTP degrades cleanly to null without throwing
        final offlineBackend = PromptBackendService(
          databaseService: db,
          userId: 'uid_http_us33',
          baseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => _FakeHttpClient((_, _, _, _) async {
            throw const SocketException('Backend unreachable');
          }),
        );
        addTearDown(offlineBackend.dispose);

        final offlineResult = await offlineBackend.recordStatuteCopy(
          labelOnly,
          isNepali: false,
        );
        expect(offlineResult, isNull);
        expect(
          await offlineBackend.hasCopiedStatute(_sec391Citation, language: 'EN'),
          isFalse,
        );
      },
    );
  });

  group('US-33 Widget — Figma 29:938 Verbatim Card & In-Card Copy Text', () {
    testWidgets(
      'renders Verbatim Statute Card tokens, header provenance pill, in-card Copy Text, and bottom CTA',
      (WidgetTester tester) async {
        configureViewport(tester, const Size(390, 844));
        await tester.pumpWidget(sheetHarness(_buildSec391Detail()));
        await openSheet(tester);

        final cardFinder = find.byKey(const Key('statute_verbatim_card'));
        final headerFinder = find.byKey(
          const Key('statute_verbatim_card_header'),
        );
        final cardCopyFinder = find.byKey(const Key('statute_card_copy_button'));
        final bottomCopyFinder = find.byKey(
          const Key('statute_sheet_copy_button'),
        );

        expect(cardFinder, findsOneWidget);
        expect(headerFinder, findsOneWidget);
        expect(cardCopyFinder, findsOneWidget);
        expect(bottomCopyFinder, findsOneWidget);

        final cardDecoration =
            tester.widget<Container>(cardFinder).decoration! as BoxDecoration;
        expect(cardDecoration.color, AppColors.surfaceLow);
        expect(cardDecoration.borderRadius, BorderRadius.circular(16));

        expect(
          find.descendant(
            of: headerFinder,
            matching: find.text('AUTHORIZED TRANSLATION'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardCopyFinder,
            matching: find.text('Copy Text'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardCopyFinder,
            matching: find.byIcon(Icons.copy_outlined),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tapping in-card Copy Text copies active EN or NP Dafa with attribution, shows SnackBar toast, and flips check state',
      (WidgetTester tester) async {
        configureViewport(tester, const Size(390, 844));
        final clipboardPayloads = installClipboardSpy();
        final recorded = <({String payload, bool isNepali})>[];

        await tester.pumpWidget(
          sheetHarness(
            _buildSec391Detail(),
            onCopyRecorded: (payload, isNepali) =>
                recorded.add((payload: payload, isNepali: isNepali)),
          ),
        );
        await openSheet(tester);

        // 1. Copy active EN translation via in-card Copy Text pill
        await tester.tap(find.byKey(const Key('statute_card_copy_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(clipboardPayloads.length, 1);
        expect(clipboardPayloads.single, '$_sec391En\n— $_sec391Citation');
        expect(recorded.length, 1);
        expect(recorded.single.isNepali, isFalse);
        expect(find.text('Statute text copied'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.text('Copied'),
          ),
          findsOneWidget,
        );

        // 2. Switch to NP Nepali Dafa tab -> resets state & updates badge
        await tester.tap(find.byKey(const Key('statute_tab_np')));
        await tester.pump();
        expect(find.text('नेपाली प्रमाणीकरण मूल पाठ'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.byIcon(Icons.copy_outlined),
          ),
          findsOneWidget,
        );

        // 3. Tap in-card Copy Text while NP tab is active -> copies Nepali Dafa
        await tester.tap(find.byKey(const Key('statute_card_copy_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(clipboardPayloads.length, 2);
        expect(clipboardPayloads.last, '$_sec391Np\n— $_sec391Citation');
        expect(recorded.length, 2);
        expect(recorded.last.isNepali, isTrue);
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );

        // Let 2s copy confirmation timer expire & verify cleanup
        await tester.pump(const Duration(seconds: 3));
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.byIcon(Icons.copy_outlined),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Nepali locale shows localized SnackBar toast and disables copy buttons when text is empty',
      (WidgetTester tester) async {
        configureViewport(tester, const Size(390, 844));
        final clipboardPayloads = installClipboardSpy();

        // Nepali locale with body text -> localized SnackBar toast
        await tester.pumpWidget(
          sheetHarness(_buildSec391Detail(), isNepali: true),
        );
        await openSheet(tester);

        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.text('पाठ कपी गर्नुहोस्'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('statute_card_copy_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(clipboardPayloads.single, '$_sec391Np\n— $_sec391Citation');
        expect(find.text('कानुनी पाठ कपी गरियो'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('statute_card_copy_button')),
            matching: find.text('कपी भयो'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('statute_sheet_close_button')));
        await tester.pumpAndSettle();

        // Empty body text -> both copy buttons disabled
        await tester.pumpWidget(
          sheetHarness(
            const StatuteCitationDetail(citationLabel: _sec391Citation),
          ),
        );
        await openSheet(tester);

        expect(find.byKey(const Key('statute_sheet_body_empty')), findsOneWidget);
        final cardCopyButton = tester.widget<OutlinedButton>(
          find.byKey(const Key('statute_card_copy_button')),
        );
        final bottomCopyButton = tester.widget<ElevatedButton>(
          find.byKey(const Key('statute_sheet_copy_button')),
        );
        expect(cardCopyButton.onPressed, isNull);
        expect(bottomCopyButton.onPressed, isNull);
      },
    );
  });

  group('US-33 Responsive E2E — MainWorkspaceScreen Chip -> Copy -> Reload', () {
    for (final vp in viewports) {
      testWidgets(
        'persists copied statute across workspace reload without overflow on ${vp.label}',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);
          final clipboardPayloads = installClipboardSpy();
          final sharedStore = InMemoryKeyValueStore();
          const uid = 'us33_e2e_user';
          const chatId = 'chat_us33_e2e';

          final db1 = PromptDatabaseService(
            store: sharedStore,
            firestoreProvider: () => null,
            defaultUserId: uid,
          );
          final backend1 = PromptBackendService(
            databaseService: db1,
            userId: uid,
            initialChatId: chatId,
            transport: (query, language, modality, history) async {
              return PromptRagReply(
                answer:
                    'Under the Muluki Civil Code 2074:\n'
                    '1. **Rent Increase Notice**: Two-year interval and written notice required [$_sec391Citation].',
                language: 'EN',
                citations: const <String>[_sec391Citation],
                citationDetails: <StatuteCitationDetail>[_buildSec391Detail()],
              );
            },
          );
          addTearDown(backend1.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.gov.np',
                userId: uid,
                promptBackendService: backend1,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            'When can rent be increased?',
          );
          await tester.pump();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();

          final assistant = backend1.messages.firstWhere(
            (m) => m.sender == 'ASSISTANT',
          );
          final chipFinder = find.byKey(
            ValueKey<String>('us17_citation_${assistant.id}_0'),
          );
          expect(chipFinder, findsOneWidget);
          await tester.ensureVisible(chipFinder);
          await tester.pumpAndSettle();
          await tester.tap(chipFinder);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('statute_citation_bottom_sheet')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('statute_verbatim_card')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // Switch to Nepali tab and tap in-card Copy Text
          await tester.tap(find.byKey(const Key('statute_tab_np')));
          await tester.pump();
          expect(find.text(_sec391Np), findsOneWidget);

          await tester.tap(find.byKey(const Key('statute_card_copy_button')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(clipboardPayloads.single, '$_sec391Np\n— $_sec391Citation');
          expect(find.text('Statute text copied'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('statute_card_copy_button')),
              matching: find.byIcon(Icons.check_rounded),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // Close sheet & verify StatuteCopyRecord persisted in DB
          await tester.tap(find.byKey(const Key('statute_sheet_close_button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('statute_citation_bottom_sheet')),
            findsNothing,
          );

          final savedCopies = await db1.loadRecentStatuteCopies(userId: uid);
          expect(savedCopies.length, 1);
          expect(savedCopies.single.citationLabel, _sec391Citation);
          expect(savedCopies.single.language, 'NP');
          expect(savedCopies.single.messageId, assistant.id);
          expect(savedCopies.single.copiedText, '$_sec391Np\n— $_sec391Citation');

          // Reload workspace on fresh backend backed by sharedStore -> initiallyCopied!
          final db2 = PromptDatabaseService(
            store: sharedStore,
            firestoreProvider: () => null,
            defaultUserId: uid,
          );
          final backend2 = PromptBackendService(
            databaseService: db2,
            userId: uid,
          );
          addTearDown(backend2.dispose);
          await backend2.loadSession(chatId);

          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('reloaded_us33_${vp.size.width.toInt()}'),
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.gov.np',
                userId: uid,
                promptBackendService: backend2,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final reloadedChip = find.byKey(
            ValueKey<String>('us17_citation_${assistant.id}_0'),
          );
          expect(reloadedChip, findsOneWidget);
          await tester.ensureVisible(reloadedChip);
          await tester.pumpAndSettle();
          await tester.tap(reloadedChip);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('statute_citation_bottom_sheet')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('statute_card_copy_button')),
              matching: find.byIcon(Icons.check_rounded),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('statute_card_copy_button')),
              matching: find.text('Copied'),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
