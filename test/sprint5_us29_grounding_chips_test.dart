import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/services.dart';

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
  group('US-29 Unit — GroundingCitationChip & GroundingSourceType', () {
    test(
      'supports camelCase and FastAPI snake_case JSON round-trip, equality, copyWith, and source classification',
      () {
        final verifiedAt = DateTime.utc(2026, 12, 16, 10, 30, 0);
        final chip = GroundingCitationChip(
          id: 'chip_sec_391',
          label: 'Muluki Dewani 2074, Sec. 391',
          displayBadge: 'Muluki Dewani 2074, Sec. 391',
          sourceType: GroundingSourceType.statute,
          actName: 'Muluki Dewani 2074',
          sectionNum: '391',
          chunkId: 'chunk_391',
          docId: 'doc_muluki_civil_2074',
          snippet:
              'Landlords must return refundable security deposits upon lawful handover.',
          retrievalSources: const <String>['dense', 'bm25', 'section_exact'],
          score: 0.912,
          verified: true,
          verifiedAt: verifiedAt,
        );

        final json = chip.toJson();
        expect(json['id'], 'chip_sec_391');
        expect(json['label'], 'Muluki Dewani 2074, Sec. 391');
        expect(json['displayBadge'], 'Muluki Dewani 2074, Sec. 391');
        expect(json['sourceType'], 'statute');
        expect(json['actName'], 'Muluki Dewani 2074');
        expect(json['sectionNum'], '391');
        expect(json['chunkId'], 'chunk_391');
        expect(json['docId'], 'doc_muluki_civil_2074');
        expect(json['retrievalSources'], <String>[
          'dense',
          'bm25',
          'section_exact',
        ]);
        expect(json['score'], 0.912);
        expect(json['verified'], isTrue);
        expect(json['verifiedAt'], verifiedAt.toIso8601String());

        final roundTrip = GroundingCitationChip.fromJson(json);
        expect(roundTrip, equals(chip));
        expect(roundTrip.hashCode, equals(chip.hashCode));

        // FastAPI snake_case CitationChipMeta JSON with Devanagari digits
        final snakeChip = GroundingCitationChip.fromJson(<String, dynamic>{
          'chip_id': 'chip_nkp_10245',
          'label': 'नेकाप २०७८, नि.नं. १०२४५',
          'display_badge': 'नेकाप २०७८, नि.नं. १०२४५',
          'source_type': 'nkp_precedent',
          'act_name': 'नेकाप २०७८',
          'decision_number': '१०२४५',
          'chunk_id': 'chunk_nkp_10245',
          'doc_id': 'nkp_2078_10245',
          'snippet':
              'सर्वोच्च अदालत नजीर: लिखित सूचना र प्रमाण अनिवार्य हुन्छ।',
          'retrieval_sources': <String>['dense', 'bm25'],
          'score': 0.884,
          'verified': false,
        });
        expect(snakeChip.id, 'chip_nkp_10245');
        expect(snakeChip.sourceType, GroundingSourceType.nkpPrecedent);
        expect(snakeChip.decisionNumber, '10245');
        expect(snakeChip.retrievalSources, <String>['dense', 'bm25']);
        expect(snakeChip.score, 0.884);
        expect(snakeChip.verified, isFalse);

        final clearedCopy = chip.copyWith(
          verified: false,
          clearVerifiedAt: true,
          clearSnippet: true,
        );
        expect(clearedCopy.verified, isFalse);
        expect(clearedCopy.verifiedAt, isNull);
        expect(clearedCopy.snippet, isNull);
        expect(clearedCopy, isNot(equals(chip)));

        // Classification matrix across statute, NKP (EN + NP), regulation, and web
        final statute = GroundingCitationExtractor.classifyLabel(
          'Muluki Dewani 2074, Sec. 391',
        );
        expect(statute.sourceType, GroundingSourceType.statute);
        expect(statute.actName, 'Muluki Dewani 2074');
        expect(statute.sectionNum, '391');

        final nkpEn = GroundingCitationExtractor.classifyLabel(
          'NKP 2078 Decision #10245',
        );
        expect(nkpEn.sourceType, GroundingSourceType.nkpPrecedent);
        expect(nkpEn.decisionNumber, '10245');

        final nkpNp = GroundingCitationExtractor.classifyLabel(
          'नेकाप २०७८, नि.नं. १०२४५',
        );
        expect(nkpNp.sourceType, GroundingSourceType.nkpPrecedent);
        expect(nkpNp.decisionNumber, '10245');

        final regulation = GroundingCitationExtractor.classifyLabel(
          'Tenancy Rules 2075',
        );
        expect(regulation.sourceType, GroundingSourceType.regulation);
        expect(regulation.sectionNum, isNull);

        final web = GroundingCitationExtractor.classifyLabel(
          'https://supremecourt.gov.np/nkp/2078/10245',
        );
        expect(web.sourceType, GroundingSourceType.web);
        expect(web.url, 'https://supremecourt.gov.np/nkp/2078/10245');
        expect(web.displayBadge, startsWith('Web: supremecourt.gov.np'));
      },
    );
  });

  group('US-29 Unit — GroundingCitationExtractor Bilingual & Deduplication', () {
    test(
      'unites explicitChips, citations, takeaways, and inline EN/NP brackets without duplication',
      () {
        const answer = '''
Landlords must refund the refundable security deposit [Muluki Dewani 2074, Sec. 391] and give prior notice [Sec. 391] under Supreme Court precedent [NKP 2078 Decision #10245] and [Tenancy Rules 2075, Rule 4].
Nepali reference: [मुलुकी देवानी संहिता, २०७४, दफा ३९१] तथा [नेकाप २०७८, नि.नं. १०२४५]।
Ignore non-citations like [note], [1], and [...].
Also consult [Web: Nepal Law Commission](https://lawcommission.gov.np/en).
''';

        final explicitChips = <GroundingCitationChip>[
          const GroundingCitationChip(
            id: 'chip_explicit_391',
            label: 'Muluki Dewani 2074, Sec. 391',
            displayBadge: 'Muluki Dewani 2074, Sec. 391',
            sourceType: GroundingSourceType.statute,
            actName: 'Muluki Dewani 2074',
            sectionNum: '391',
            chunkId: 'chunk_explicit_391',
            snippet: 'Security deposit refund mandate.',
            retrievalSources: <String>['dense', 'section_exact'],
            score: 0.95,
          ),
        ];

        const takeaways = <StatutoryTakeaway>[
          StatutoryTakeaway(
            index: 1,
            code: '01',
            title: 'Deposit Refund',
            summary: 'Refund security deposit upon handover.',
            citation: 'Muluki Dewani 2074, Sec. 391; NKP 2078 Decision #10245',
          ),
        ];

        final extracted = GroundingCitationExtractor.extract(
          content: answer,
          citations: const <String>[
            'Muluki Dewani 2074, Sec. 391',
            'NKP 2078 Decision #10245',
          ],
          takeaways: takeaways,
          explicitChips: explicitChips,
          language: 'EN',
        );

        final labels = extracted.map((c) => c.label).toList();
        expect(
          labels.where((l) => l == 'Muluki Dewani 2074, Sec. 391').length,
          1,
        );
        expect(
          labels.where((l) => l == 'NKP 2078 Decision #10245').length,
          1,
        );
        expect(labels.contains('Sec. 391'), isFalse);
        expect(labels, contains('Tenancy Rules 2075, Rule 4'));
        expect(labels, contains('मुलुकी देवानी संहिता, २०७४, दफा ३९१'));
        expect(labels, contains('नेकाप २०७८, नि.नं. १०२४५'));
        expect(labels, contains('Nepal Law Commission'));
        expect(
          labels.any((l) => l == 'note' || l == '1' || l == '...'),
          isFalse,
        );

        final sec391 = extracted.firstWhere(
          (c) => c.label == 'Muluki Dewani 2074, Sec. 391',
        );
        expect(sec391.id, 'chip_explicit_391');
        expect(sec391.snippet, 'Security deposit refund mandate.');
        expect(sec391.score, 0.95);

        final npStatute = extracted.firstWhere(
          (c) => c.label == 'मुलुकी देवानी संहिता, २०७४, दफा ३९१',
        );
        expect(npStatute.sourceType, GroundingSourceType.statute);
        expect(npStatute.sectionNum, '391');

        final npNkp = extracted.firstWhere(
          (c) => c.label == 'नेकाप २०७८, नि.नं. १०२४५',
        );
        expect(npNkp.sourceType, GroundingSourceType.nkpPrecedent);
        expect(npNkp.decisionNumber, '10245');

        final webChip = extracted.firstWhere(
          (c) => c.label == 'Nepal Law Commission',
        );
        expect(webChip.sourceType, GroundingSourceType.web);
        expect(webChip.url, 'https://lawcommission.gov.np/en');
      },
    );
  });

  group('US-29 Unit — PromptRagReply, Firestore Gate & DB Persistence', () {
    test(
      'PromptRagReply.fromChatResponseJson hydrates citation_chips and enriches them with chunks metadata',
      () {
        final reply = PromptRagReply.fromChatResponseJson(<String, dynamic>{
          'answer':
              '01. **Deposit Refund**: Return deposit after lawful handover [Muluki Dewani 2074, Sec. 391].\n'
              '02. **Precedent Rule**: Written notice is mandatory [NKP 2078 Decision #10245].',
          'language': 'EN',
          'provider': 'gemini',
          'model': 'gemini-2.5-flash',
          'used_rag': true,
          'used_web_search': false,
          'citations': const <String>[
            'Muluki Dewani 2074, Sec. 391',
            'NKP 2078 Decision #10245',
          ],
          'citation_chips': <Map<String, dynamic>>[
            <String, dynamic>{
              'chip_id': 'chip_391',
              'label': 'Muluki Dewani 2074, Sec. 391',
              'display_badge': 'Muluki Dewani 2074, Sec. 391',
              'source_type': 'statute',
              'act_name': 'Muluki Dewani 2074',
              'section_num': '391',
              'chunk_id': 'chunk_391',
            },
            <String, dynamic>{
              'chip_id': 'chip_10245',
              'label': 'NKP 2078 Decision #10245',
              'display_badge': 'NKP 2078 Decision #10245',
              'source_type': 'nkp_precedent',
              'decision_number': '10245',
              'chunk_id': 'chunk_10245',
            },
          ],
          'chunks': <Map<String, dynamic>>[
            <String, dynamic>{
              'chunk_id': 'chunk_391',
              'doc_id': 'doc_muluki_2074',
              'act_name': 'Muluki Dewani 2074',
              'section_num': '391',
              'citation_label': 'Muluki Dewani 2074, Sec. 391',
              'category': 'CODES',
              'text': 'Verbatim Section 391 excerpt from Muluki Civil Code 2074.',
              'retrieval_sources': <String>['dense', 'bm25'],
              'score': 0.94,
            },
            <String, dynamic>{
              'chunk_id': 'chunk_10245',
              'doc_id': 'doc_nkp_2078',
              'act_name': 'NKP 2078',
              'citation_label': 'NKP 2078 Decision #10245',
              'category': 'NKP',
              'excerpt':
                  'Supreme Court precedent holding 35-day notice mandatory.',
              'retrieval_sources': <String>['dense'],
              'score': 0.89,
            },
          ],
        });

        expect(reply.groundingChips.length, 2);

        final chip391 = reply.groundingChips[0];
        expect(chip391.id, 'chip_391');
        expect(chip391.sourceType, GroundingSourceType.statute);
        expect(chip391.docId, 'doc_muluki_2074');
        expect(
          chip391.snippet,
          'Verbatim Section 391 excerpt from Muluki Civil Code 2074.',
        );
        expect(chip391.retrievalSources, <String>['dense', 'bm25']);
        expect(chip391.score, 0.94);

        final chip10245 = reply.groundingChips[1];
        expect(chip10245.id, 'chip_10245');
        expect(chip10245.sourceType, GroundingSourceType.nkpPrecedent);
        expect(chip10245.decisionNumber, '10245');
        expect(chip10245.docId, 'doc_nkp_2078');
        expect(
          chip10245.snippet,
          'Supreme Court precedent holding 35-day notice mandatory.',
        );
        expect(chip10245.score, 0.89);

        final record = PromptMessageRecord(
          id: 'msg_us29_1',
          userId: 'uid_us29',
          chatId: 'chat_us29',
          sender: 'ASSISTANT',
          content: reply.answer,
          citations: reply.citations,
          takeaways: reply.takeaways,
          groundingChips: reply.groundingChips,
          createdAt: DateTime.utc(2026, 12, 16, 10, 30, 0),
        );
        final firestoreMap = record.toFirestoreMap();
        expect(firestoreMap.containsKey('groundingChips'), isFalse);
        expect(firestoreMap.containsKey('citation_chips'), isFalse);

        final localJson = record.toJson();
        expect(localJson['groundingChips'], isA<List<dynamic>>());
        expect(
          PromptMessageRecord.fromJson(localJson).groundingChips,
          equals(reply.groundingChips),
        );
      },
    );

    test(
      'ChatMessage preserves groundingChips locally while toFirestoreCreate keeps exact 9 firestore.rules keys',
      () {
        final createdAt = DateTime.utc(2026, 12, 16, 10, 30, 0);
        final chip = GroundingCitationExtractor.classifyLabel(
          'NKP 2078 Decision #10245',
          snippet: 'Eviction requires 35-day notice.',
          chunkId: 'chunk_nkp_1',
          docId: 'nkp_2078',
        ).copyWith(
          retrievalSources: const <String>['dense', 'bm25'],
          score: 0.91,
        );

        final message = ChatMessage(
          id: 'msg_chat_us29',
          userId: 'uid_chat_us29',
          chatId: 'chat_chat_us29',
          sender: 'ASSISTANT',
          content:
              '01. **Notice**: Serve 35-day notice [NKP 2078 Decision #10245].',
          citations: const <String>['NKP 2078 Decision #10245'],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: createdAt,
          groundingChips: <GroundingCitationChip>[chip],
        );

        expect(message.groundingChips, equals(<GroundingCitationChip>[chip]));

        final firestoreCreate = message.toFirestoreCreate(
          useServerTimestamp: false,
        );
        expect(
          firestoreCreate.keys.toSet(),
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
        expect(firestoreCreate.containsKey('groundingChips'), isFalse);
        expect(firestoreCreate.containsKey('takeaways'), isFalse);
        expect(firestoreCreate['createdAt'], isA<Timestamp>());

        final localJson = message.toJson();
        expect(localJson['groundingChips'], isA<List<dynamic>>());
        final restored = ChatMessage.fromJson(localJson);
        expect(restored.groundingChips, equals(<GroundingCitationChip>[chip]));

        // When loading a raw Firestore document without groundingChips, chips auto-hydrate
        final firestoreHydrated = ChatMessage.fromJson(<String, dynamic>{
          ...firestoreCreate,
          'id': 'msg_chat_us29',
        });
        expect(firestoreHydrated.groundingChips.length, 1);
        expect(
          firestoreHydrated.groundingChips.first.sourceType,
          GroundingSourceType.nkpPrecedent,
        );
        expect(firestoreHydrated.groundingChips.first.decisionNumber, '10245');
      },
    );

    test(
      'PromptDatabaseService and ChatHistoryService persist citation metadata and verified labels across reloads',
      () async {
        final store = InMemoryKeyValueStore();
        const uid = 'uid_persist_us29';
        const chatId = 'chat_persist_us29';
        const msgId = 'msg_persist_us29';

        // 1. PromptDatabaseService persistence + verification reload
        final db1 = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: uid,
        );
        final chip = GroundingCitationExtractor.classifyLabel(
          'Muluki Dewani 2074, Sec. 391',
          snippet: 'Landlords must refund deposits after verified dues.',
          chunkId: 'chunk_db_391',
          docId: 'doc_db_391',
        ).copyWith(
          retrievalSources: const <String>['dense', 'bm25'],
          score: 0.93,
        );

        await db1.upsertSession(
          PromptChatSessionRecord(
            id: chatId,
            userId: uid,
            title: 'Deposit check',
            lastMessage: 'Check deposit',
            createdAt: DateTime.utc(2026, 12, 16, 10, 0),
            updatedAt: DateTime.utc(2026, 12, 16, 10, 0),
          ),
        );
        await db1.insertMessage(
          PromptMessageRecord(
            id: msgId,
            userId: uid,
            chatId: chatId,
            sender: 'ASSISTANT',
            content:
                'Deposit refund rules apply [Muluki Dewani 2074, Sec. 391].',
            citations: const <String>['Muluki Dewani 2074, Sec. 391'],
            groundingChips: <GroundingCitationChip>[chip],
            createdAt: DateTime.utc(2026, 12, 16, 10, 1),
          ),
        );

        await db1.recordCitationVerification(
          uid,
          'Muluki Dewani 2074, Sec. 391',
        );
        // Duplicate verification with case variance stays deduplicated
        await db1.recordCitationVerification(
          uid,
          'muluki dewani 2074, sec. 391',
        );

        final db2 = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: uid,
        );
        final verifiedDbLabels = await db2.loadVerifiedCitationLabels(uid);
        expect(verifiedDbLabels, <String>['Muluki Dewani 2074, Sec. 391']);

        final reloadedMeta = await db2.loadCitationMetadata(
          chatId,
          msgId,
          userId: uid,
        );
        expect(reloadedMeta.length, 1);
        expect(reloadedMeta.first.verified, isTrue);
        expect(reloadedMeta.first.verifiedAt, isNotNull);
        expect(
          reloadedMeta.first.snippet,
          'Landlords must refund deposits after verified dues.',
        );

        final reloadedMessages = await db2.getMessages(chatId, userId: uid);
        expect(reloadedMessages.length, 1);
        expect(reloadedMessages.first.groundingChips.first.verified, isTrue);

        // 2. ChatHistoryService verification persistence + HTTP backend hydration
        final payloadJson = jsonEncode(<String, dynamic>{
          'answer':
              '01. **Precedent**: Written notice is mandatory [NKP 2078 Decision #10245].',
          'language': 'EN',
          'citations': const <String>['NKP 2078 Decision #10245'],
          'citation_chips': <Map<String, dynamic>>[
            <String, dynamic>{
              'chip_id': 'chip_srv_10245',
              'label': 'NKP 2078 Decision #10245',
              'display_badge': 'NKP 2078 Decision #10245',
              'source_type': 'nkp_precedent',
              'decision_number': '10245',
              'chunk_id': 'chunk_srv_10245',
            },
          ],
          'chunks': <Map<String, dynamic>>[
            <String, dynamic>{
              'chunk_id': 'chunk_srv_10245',
              'doc_id': 'nkp_2078',
              'act_name': 'NKP 2078',
              'citation_label': 'NKP 2078 Decision #10245',
              'category': 'NKP',
              'text': 'Supreme Court NKP 2078 Decision #10245 holding.',
              'retrieval_sources': <String>['dense', 'bm25'],
              'score': 0.92,
            },
          ],
        });

        final chatStore = InMemoryKeyValueStore();
        final chat1 = ChatHistoryService(
          localStore: chatStore,
          backendBaseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => _FakeHttpClient(
            (_, _, _, _) async => _FakeHttpClientResponse(
              statusCode: HttpStatus.ok,
              body: payloadJson,
            ),
          ),
        );
        final turn = await chat1.submitQuery(
          uid,
          query: 'Explain NKP eviction precedent',
          language: 'EN',
        );
        expect(turn.assistantMessage.groundingChips.length, 1);
        final srvChip = turn.assistantMessage.groundingChips.first;
        expect(srvChip.sourceType, GroundingSourceType.nkpPrecedent);
        expect(srvChip.decisionNumber, '10245');
        expect(srvChip.docId, 'nkp_2078');
        expect(srvChip.snippet, 'Supreme Court NKP 2078 Decision #10245 holding.');
        expect(srvChip.retrievalSources, <String>['dense', 'bm25']);
        expect(srvChip.score, 0.92);
        expect(srvChip.verified, isFalse);

        await chat1.verifyCitationChip(uid, 'NKP 2078 Decision #10245');

        final chat2 = ChatHistoryService.localFallback(localStore: chatStore);
        final verifiedChatLabels = await chat2.loadVerifiedCitationLabels(uid);
        expect(verifiedChatLabels, <String>['NKP 2078 Decision #10245']);

        final reloadedThreadMsgs = await chat2.loadMessages(
          uid,
          turn.thread.id,
        );
        expect(reloadedThreadMsgs.last.groundingChips.first.verified, isTrue);
        expect(
          reloadedThreadMsgs.last.groundingChips.first.verifiedAt,
          isNotNull,
        );
      },
    );

    test(
      'PromptBackendService propagates SSE citation_chips, offline NKP precedents, and recordCitationVerification',
      () async {
        final store = InMemoryKeyValueStore();
        const uid = 'uid_backend_us29';

        // 1. SSE stream meta + done hydration and verification persistence
        final db1 = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: uid,
        );
        final streamBackend = PromptBackendService(
          databaseService: db1,
          userId: uid,
          initialChatId: 'chat_stream_us29',
          streamTransport: (query, language, modality, history) async* {
            yield const PromptStreamEvent(
              citations: <String>['Muluki Civil Code 2074, Sec. 391'],
              groundingChips: <GroundingCitationChip>[
                GroundingCitationChip(
                  id: 'chip_stream_391',
                  label: 'Muluki Civil Code 2074, Sec. 391',
                  displayBadge: 'Muluki Civil Code 2074, Sec. 391',
                  sourceType: GroundingSourceType.statute,
                  actName: 'Muluki Civil Code 2074',
                  sectionNum: '391',
                  snippet: 'Refund security deposit on handover.',
                  retrievalSources: <String>['dense', 'section_exact'],
                  score: 0.96,
                ),
              ],
              language: 'EN',
            );
            yield const PromptStreamEvent(
              tokenDelta:
                  '01. **Deposit Refund**: Refund security deposit [Muluki Civil Code 2074, Sec. 391].',
            );
          },
        );
        addTearDown(streamBackend.dispose);

        final streamedMsg = await streamBackend.submitPrompt(
          'What is the deposit refund law?',
        );
        expect(streamedMsg, isNotNull);
        expect(streamedMsg!.groundingChips.length, 1);
        expect(
          streamedMsg.groundingChips.first.snippet,
          'Refund security deposit on handover.',
        );
        expect(streamedMsg.groundingChips.first.verified, isFalse);

        await streamBackend.recordCitationVerification(
          'Muluki Civil Code 2074, Sec. 391',
          messageId: streamedMsg.id,
        );
        expect(
          streamBackend.messages.last.groundingChips.first.verified,
          isTrue,
        );
        expect(
          await streamBackend.loadVerifiedCitationLabels(),
          <String>['Muluki Civil Code 2074, Sec. 391'],
        );

        // Reload in fresh PromptBackendService instance
        final db2 = PromptDatabaseService(
          store: store,
          firestoreProvider: () => null,
          defaultUserId: uid,
        );
        final reloadedBackend = PromptBackendService(
          databaseService: db2,
          userId: uid,
        );
        addTearDown(reloadedBackend.dispose);
        await reloadedBackend.loadSession('chat_stream_us29');
        expect(
          reloadedBackend.messages.last.groundingChips.first.verified,
          isTrue,
        );
        expect(
          reloadedBackend.messages.last.groundingChips.first.verifiedAt,
          isNotNull,
        );

        // 2. Offline fallback reply emits NKP precedent + statute chips with snippets
        final offlineReply = PromptBackendService.buildGroundedFallbackReply(
          query: 'Explain residential tenancy deposit refund and notice period',
          language: 'EN',
        );
        expect(offlineReply.isFallback, isTrue);
        expect(
          offlineReply.groundingChips.any(
            (c) =>
                c.sourceType == GroundingSourceType.nkpPrecedent &&
                c.decisionNumber == '10245',
          ),
          isTrue,
        );
        expect(
          offlineReply.groundingChips.any(
            (c) =>
                c.sourceType == GroundingSourceType.statute &&
                c.sectionNum == '391' &&
                c.snippet != null,
          ),
          isTrue,
        );
      },
    );
  });
}
