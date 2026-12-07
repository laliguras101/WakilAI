import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/services.dart';

class _FirestoreOp {
  final String type;
  final String path;
  final Map<String, dynamic>? payload;

  _FirestoreOp(this.type, this.path, [this.payload]);
}

class _InMemoryFirestoreStore {
  final Map<String, Map<String, dynamic>> docs =
      <String, Map<String, dynamic>>{};
  final List<_FirestoreOp> ops = <_FirestoreOp>[];
  DateTime _serverClock = DateTime.utc(2026, 12, 7, 10, 0, 0);

  Timestamp nextServerTimestamp() {
    _serverClock = _serverClock.add(const Duration(milliseconds: 10));
    return Timestamp.fromDate(_serverClock);
  }

  Map<String, dynamic> resolveServerFields(Map<String, dynamic> raw) {
    final resolved = <String, dynamic>{};
    raw.forEach((key, value) {
      resolved[key] = value is FieldValue ? nextServerTimestamp() : value;
    });
    return resolved;
  }
}

// ignore: subtype_of_sealed_class
class _FakeDocumentSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  @override
  final String id;
  final Map<String, dynamic>? _data;

  _FakeDocumentSnapshot(this.id, this._data);

  @override
  bool get exists => _data != null;

  @override
  Map<String, dynamic>? data() =>
      _data == null ? null : Map<String, dynamic>.from(_data);
}

// ignore: subtype_of_sealed_class
class _FakeQueryDocumentSnapshot extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  @override
  final String id;
  final Map<String, dynamic> _data;
  @override
  final DocumentReference<Map<String, dynamic>> reference;

  _FakeQueryDocumentSnapshot(this.id, this._data, this.reference);

  @override
  bool get exists => true;

  @override
  Map<String, dynamic> data() => Map<String, dynamic>.from(_data);
}

// ignore: subtype_of_sealed_class
class _FakeQuerySnapshot extends Fake
    implements QuerySnapshot<Map<String, dynamic>> {
  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;

  _FakeQuerySnapshot(this.docs);
}

// ignore: subtype_of_sealed_class
class _FakeDocumentReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  final _InMemoryFirestoreStore _store;
  @override
  final String path;

  _FakeDocumentReference(this._store, this.path);

  @override
  String get id => path.split('/').last;

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _FakeCollectionReference(_store, '$path/$collectionPath');
  }

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    _store.ops.add(_FirestoreOp('get', path));
    return _FakeDocumentSnapshot(id, _store.docs[path]);
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    final rawCopy = Map<String, dynamic>.from(data);
    final resolved = _store.resolveServerFields(rawCopy);
    if (options?.merge == true && _store.docs.containsKey(path)) {
      _store.docs[path] = <String, dynamic>{
        ..._store.docs[path]!,
        ...resolved,
      };
    } else {
      _store.docs[path] = resolved;
    }
    _store.ops.add(_FirestoreOp('set', path, rawCopy));
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    final existing = Map<String, dynamic>.from(
      _store.docs[path] ?? <String, dynamic>{},
    );
    final updateCopy = <String, dynamic>{};
    data.forEach((key, value) {
      final keyStr = key.toString();
      final resolvedVal = value is FieldValue
          ? _store.nextServerTimestamp()
          : value;
      existing[keyStr] = resolvedVal;
      updateCopy[keyStr] = resolvedVal;
    });
    _store.docs[path] = existing;
    _store.ops.add(_FirestoreOp('update', path, updateCopy));
  }

  @override
  Future<void> delete() async {
    _store.docs.remove(path);
    _store.ops.add(_FirestoreOp('delete', path));
  }
}

// ignore: subtype_of_sealed_class
class _FakeCollectionReference extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  final _InMemoryFirestoreStore _store;
  @override
  final String path;

  _FakeCollectionReference(this._store, this.path);

  @override
  DocumentReference<Map<String, dynamic>> doc([String? docPath]) {
    final resolved = (docPath == null || docPath.isEmpty)
        ? 'auto_${_store.ops.length + 1}'
        : docPath;
    return _FakeDocumentReference(_store, '$path/$resolved');
  }

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    final prefix = '$path/';
    final matching = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    _store.docs.forEach((docPath, docData) {
      if (docPath.startsWith(prefix)) {
        final remainder = docPath.substring(prefix.length);
        if (!remainder.contains('/')) {
          matching.add(
            _FakeQueryDocumentSnapshot(
              remainder,
              docData,
              _FakeDocumentReference(_store, docPath),
            ),
          );
        }
      }
    });
    return _FakeQuerySnapshot(matching);
  }
}

// ignore: subtype_of_sealed_class
class _FakeFirebaseFirestore extends Fake implements FirebaseFirestore {
  final _InMemoryFirestoreStore store = _InMemoryFirestoreStore();

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _FakeCollectionReference(store, collectionPath);
  }
}

class _FakeHttpHeaders extends Fake implements HttpHeaders {
  @override
  ContentType? contentType;
  final Map<String, Object> values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value;
  }
}

class _FakeHttpClientResponse extends Fake implements HttpClientResponse {
  @override
  final int statusCode;
  final List<int> _bodyBytes;

  _FakeHttpClientResponse(this.statusCode, String body)
    : _bodyBytes = utf8.encode(body);

  @override
  Stream<S> transform<S>(StreamTransformer<List<int>, S> streamTransformer) {
    return Stream<List<int>>.value(_bodyBytes).transform(streamTransformer);
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bodyBytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

typedef _FakeHttpPostHandler =
    Future<HttpClientResponse> Function(
      Uri uri,
      String method,
      HttpHeaders headers,
      String body,
    );

class _FakeHttpClientRequest extends Fake implements HttpClientRequest {
  @override
  final Uri uri;
  @override
  final String method;
  final _FakeHttpPostHandler _onClose;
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

class _FakeHttpClient extends Fake implements HttpClient {
  final _FakeHttpPostHandler _onPost;
  final VoidCallback? _onClose;

  @override
  Duration? connectionTimeout;

  _FakeHttpClient({
    required this._onPost,
    this._onClose,
  });

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    return _FakeHttpClientRequest('POST', url, _onPost);
  }

  @override
  void close({bool force = false}) {
    _onClose?.call();
  }
}

void main() {
  group('Sprint 4 QA — US-22 RAG Takeaway Contract & US-27 Firestore Storage', () {
    test(
      'US-22: ChatHistoryService._callBackendChat parses EN & NP FastAPI /api/v1/chat takeaways, citations, and language',
      () async {
        Uri? capturedUri;
        String? capturedMethod;
        ContentType? capturedContentType;
        Map<String, dynamic>? capturedPayload;
        var clientClosed = false;

        final responses = <String>[
          // 1. Prose-only answer + structured snake_case takeaways from FastAPI RAG
          jsonEncode(<String, dynamic>{
            'answer':
                'Under Muluki Civil Code 2074, residential leases follow strict statutory protections.\n\n'
                'Note: Statutory guidance only.',
            'language': 'EN',
            'citations': <Map<String, dynamic>>[
              <String, dynamic>{
                'doc_id': 'muluki_386',
                'act_name': 'Muluki Civil Code 2074',
                'citation_label': 'Muluki Civil Code 2074, Sec. 386',
              },
              <String, dynamic>{
                'doc_id': 'muluki_394',
                'act_name': 'Muluki Civil Code 2074',
                'citation_label': 'Muluki Civil Code 2074, Sec. 394',
              },
            ],
            'takeaways': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 1,
                'code': '01',
                'title': 'Written Agreement',
                'summary': 'Monthly rent above NPR 20,000 requires a written lease.',
                'citation': 'Muluki Civil Code 2074, Sec. 386',
                'highlight_tag': 'NPR 20,000',
              },
              <String, dynamic>{
                'index': 2,
                'code': '02',
                'title': 'Eviction Notice',
                'summary': 'Serve a 35-day notice in writing prior to termination.',
                'citation': 'Muluki Civil Code 2074, Sec. 394',
                'highlight_tag': '35-day notice',
              },
            ],
          }),
          // 2. Bilingual Nepali response already containing ०१./०२. items + takeaways
          jsonEncode(<String, dynamic>{
            'answer':
                'मुलुकी देवानी संहिता २०७४ अनुसार घरबहाल नियमहरू:\n'
                '०१. **लिखित सम्झौता**: मासिक रु. २०,००० भन्दा बढी बहालमा लिखित सम्झौता अनिवार्य छ [मुलुकी देवानी संहिता, २०७४, दफा ३८६]।\n'
                '०२. **सूचना म्याद**: खाली गराउनुअघि ३५ दिनको लिखित सूचना दिनुपर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।',
            'language': 'NP',
            'citations': <Map<String, dynamic>>[
              <String, dynamic>{
                'citation_label': 'मुलुकी देवानी संहिता, २०७४, दफा ३८६',
              },
              <String, dynamic>{
                'citation_label': 'मुलुकी देवानी संहिता, २०७४, दफा ३९४',
              },
            ],
            'takeaways': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 1,
                'code': '01',
                'title': 'लिखित सम्झौता',
                'summary': 'मासिक रु. २०,००० भन्दा बढी बहालमा लिखित सम्झौता अनिवार्य छ।',
                'citation': 'मुलुकी देवानी संहिता, २०७४, दफा ३८६',
                'highlight_tag': 'रु. २०,०००',
              },
              <String, dynamic>{
                'index': 2,
                'code': '02',
                'title': 'सूचना म्याद',
                'summary': 'खाली गराउनुअघि ३५ दिनको लिखित सूचना दिनुपर्छ।',
                'citation': 'मुलुकी देवानी संहिता, २०७४, दफा ३९४',
                'highlight_tag': '३५ दिन',
              },
            ],
          }),
          // 3. Unnumbered refusal with empty takeaways array
          jsonEncode(<String, dynamic>{
            'answer':
                'Insufficient statutory context was found in the provided sources.',
            'language': 'EN',
            'citations': const <dynamic>[],
            'takeaways': const <dynamic>[],
          }),
        ];

        var callIndex = 0;
        final service = ChatHistoryService(
          localStore: InMemoryKeyValueStore(),
          backendBaseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => _FakeHttpClient(
            onPost: (uri, method, headers, body) async {
              capturedUri = uri;
              capturedMethod = method;
              capturedContentType = headers.contentType;
              capturedPayload = jsonDecode(body) as Map<String, dynamic>;
              final payload = responses[callIndex];
              callIndex += 1;
              return _FakeHttpClientResponse(HttpStatus.ok, payload);
            },
            onClose: () => clientClosed = true,
          ),
        );

        // Turn 1 (EN): Prose answer + structured takeaways formatted canonically for persistence
        final turn1 = await service.appendTurn(
          'uid_qa_rag',
          '',
          'What are residential lease rules in Nepal?',
          language: 'EN',
        );
        expect(capturedUri.toString(), 'http://127.0.0.1:8000/api/v1/chat');
        expect(capturedMethod, 'POST');
        expect(capturedContentType?.mimeType, ContentType.json.mimeType);
        expect(capturedPayload!['language'], 'EN');
        expect(capturedPayload!['use_rag'], isTrue);
        expect(capturedPayload!['web_search'], 'auto');
        expect(clientClosed, isTrue);

        expect(turn1.thread.language, 'EN');
        expect(turn1.assistantMessage.citations, <String>[
          'Muluki Civil Code 2074, Sec. 386',
          'Muluki Civil Code 2074, Sec. 394',
        ]);
        expect(turn1.assistantMessage.takeaways.length, 2);
        expect(turn1.assistantMessage.takeaways[0].highlightTag, 'NPR 20,000');
        expect(turn1.assistantMessage.takeaways[1].highlightTag, '35-day notice');
        expect(turn1.assistantMessage.content, contains('01. **Written Agreement**'));
        expect(turn1.assistantMessage.content, contains('02. **Eviction Notice**'));
        expect(turn1.assistantMessage.content, contains('Note: Statutory guidance only.'));

        // Turn 2 (NP): Already-numbered Devanagari answer preserves ०१./०२. and Nepali takeaways
        final turn2 = await service.appendTurn(
          'uid_qa_rag',
          turn1.thread.id,
          'नेपालमा घरबहाल नियम के छ?',
          language: 'NP',
        );
        expect(turn2.thread.language, 'NP');
        expect(turn2.assistantMessage.takeaways.length, 2);
        expect(turn2.assistantMessage.takeaways[0].highlightTag, 'रु. २०,०००');
        expect(turn2.assistantMessage.takeaways[1].highlightTag, '३५ दिन');
        expect(
          turn2.assistantMessage.citations,
          <String>[
            'मुलुकी देवानी संहिता, २०७४, दफा ३८६',
            'मुलुकी देवानी संहिता, २०७४, दफा ३९४',
          ],
        );

        // Turn 3: Empty takeaways preserved as []
        final turn3 = await service.appendTurn(
          'uid_qa_rag',
          turn1.thread.id,
          'Unknown unindexed regulation?',
          language: 'EN',
        );
        expect(turn3.assistantMessage.takeaways, isEmpty);
      },
    );

    test(
      'US-27 & US-22: FakeFirebaseFirestore persists strict 9-field ChatMessage and deserializes takeaways on fresh reload',
      () async {
        final fakeFirestore = _FakeFirebaseFirestore();
        const uid = 'uid_qa_firestore';

        final backendJson = jsonEncode(<String, dynamic>{
          'answer':
              'Key statutory tenancy rules under the Muluki Civil Code 2074:\n\n'
              'Note: General legal reference under Nepalese law.',
          'language': 'EN',
          'citations': <Map<String, dynamic>>[
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 386',
            },
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 394',
            },
          ],
          'takeaways': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 1,
              'code': '01',
              'title': 'Written Contract',
              'summary': 'Leases over NPR 20,000 per month require a written contract.',
              'citation': 'Muluki Civil Code 2074, Sec. 386',
              'highlight_tag': 'NPR 20,000',
            },
            <String, dynamic>{
              'index': 2,
              'code': '02',
              'title': '35-Day Notice',
              'summary': 'Provide a 35-day notice before evicting a tenant.',
              'citation': 'Muluki Civil Code 2074, Sec. 394',
              'highlight_tag': '35-day notice',
            },
            <String, dynamic>{
              'index': 3,
              'code': '03',
              'title': '15-Day Cure Window',
              'summary': 'Allow a 15-day cure window for overdue rent arrears.',
              'citation': 'Muluki Civil Code 2074, Sec. 394',
              'highlight_tag': '15-day cure window',
            },
          ],
        });

        final writerService = ChatHistoryService(
          firestoreOverride: fakeFirestore,
          localStore: InMemoryKeyValueStore(),
          backendBaseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => _FakeHttpClient(
            onPost: (_, _, _, _) async =>
                _FakeHttpClientResponse(HttpStatus.ok, backendJson),
          ),
        );

        final turn = await writerService.appendTurn(
          uid,
          '',
          'Tenancy contract rules in Nepal?',
          language: 'EN',
        );

        final chatDocPath = 'users/$uid/chats/${turn.thread.id}';
        final userMsgPath = '$chatDocPath/messages/${turn.userMessage.id}';
        final assistantMsgPath =
            '$chatDocPath/messages/${turn.assistantMessage.id}';

        // Verify strict Firestore parent gate order
        final setPaths = fakeFirestore.store.ops
            .where((op) => op.type == 'set')
            .map((op) => op.path)
            .toList();
        expect(setPaths.indexOf(chatDocPath), 0);
        expect(setPaths.indexOf(userMsgPath), greaterThan(0));
        expect(
          setPaths.indexOf(assistantMsgPath),
          greaterThan(setPaths.indexOf(userMsgPath)),
        );

        // Verify strict 9-field compliance on BOTH user & assistant Firestore message docs
        const expectedMessageKeys = <String>{
          'userId',
          'chatId',
          'sender',
          'content',
          'citations',
          'hasCanvasDoc',
          'canvasDocId',
          'flagged',
          'createdAt',
        };

        final userFirestoreDoc = fakeFirestore.store.docs[userMsgPath]!;
        final assistantFirestoreDoc =
            fakeFirestore.store.docs[assistantMsgPath]!;
        expect(userFirestoreDoc.keys.toSet(), equals(expectedMessageKeys));
        expect(assistantFirestoreDoc.keys.toSet(), equals(expectedMessageKeys));
        expect(assistantFirestoreDoc.containsKey('takeaways'), isFalse);
        expect(assistantFirestoreDoc.containsKey('id'), isFalse);
        expect(assistantFirestoreDoc.containsKey('language'), isFalse);
        expect(assistantFirestoreDoc['sender'], 'ASSISTANT');
        expect(
          assistantFirestoreDoc['content'],
          contains('01. **Written Contract**'),
        );

        // Fresh ChatHistoryService with EMPTY localStore must reconstruct takeaways from Firestore content
        final readerService = ChatHistoryService(
          firestoreOverride: fakeFirestore,
          localStore: InMemoryKeyValueStore(),
        );
        final reloadedThreads = await readerService.loadThreads(uid);
        expect(reloadedThreads.length, 1);
        expect(reloadedThreads.first.id, turn.thread.id);

        final reloadedMessages = await readerService.loadMessages(
          uid,
          turn.thread.id,
        );
        expect(reloadedMessages.length, 2);
        expect(reloadedMessages[0].sender, 'USER');
        expect(reloadedMessages[0].takeaways, isEmpty);

        final reloadedAssistant = reloadedMessages[1];
        expect(reloadedAssistant.sender, 'ASSISTANT');
        expect(reloadedAssistant.takeaways.length, 3);
        expect(
          reloadedAssistant.takeaways.map((t) => t.code),
          <String>['01', '02', '03'],
        );
        expect(
          reloadedAssistant.takeaways.map((t) => t.title),
          <String>['Written Contract', '35-Day Notice', '15-Day Cure Window'],
        );
        expect(
          reloadedAssistant.takeaways.map((t) => t.highlightTag),
          <String?>['NPR 20,000', '35-day notice', '15-day cure window'],
        );
        expect(
          reloadedAssistant.takeaways[0].citation,
          'Muluki Civil Code 2074, Sec. 386',
        );
        expect(
          reloadedAssistant.takeaways[1].citation,
          'Muluki Civil Code 2074, Sec. 394',
        );
        expect(
          reloadedAssistant.takeaways[2].citation,
          'Muluki Civil Code 2074, Sec. 394',
        );

        // Verify splitContent recovers leadSummary + takeaways + disclaimerNote consistently
        final split = StatutoryTakeawayParser.splitContent(
          reloadedAssistant.content,
          citations: reloadedAssistant.citations,
          explicitTakeaways: reloadedAssistant.takeaways,
        );
        expect(
          split.leadSummary,
          'Key statutory tenancy rules under the Muluki Civil Code 2074:',
        );
        expect(
          split.disclaimerNote,
          'Note: General legal reference under Nepalese law.',
        );
        expect(split.takeaways.length, 3);
      },
    );

    test(
      'US-22 & US-27: PromptBackendService HttpOverrides /api/v1/chat and PromptDatabaseService Firestore round-trip hydrate takeaways',
      () async {
        final fakeFirestore = _FakeFirebaseFirestore();
        const uid = 'uid_prompt_db_qa';
        const chatId = 'chat_prompt_db_qa';

        final backendJson = jsonEncode(<String, dynamic>{
          'answer':
              'Nepali tenancy rules require written contracts and advance notice.',
          'language': 'EN',
          'provider': 'gemini',
          'model': 'gemini-2.5-flash',
          'used_rag': true,
          'used_web_search': false,
          'citations': <Map<String, dynamic>>[
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 386',
            },
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 394',
            },
          ],
          'takeaways': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 1,
              'code': '01',
              'title': 'Written Agreement',
              'summary': 'Rent above NPR 20,000 requires a written lease.',
              'citation': 'Muluki Civil Code 2074, Sec. 386',
              'highlight_tag': 'NPR 20,000',
            },
            <String, dynamic>{
              'index': 2,
              'code': '02',
              'title': 'Vacate Notice',
              'summary': 'Landlords must issue a 35-day notice before eviction.',
              'citation': 'Muluki Civil Code 2074, Sec. 394',
              'highlight_tag': '35-day notice',
            },
          ],
        });

        var zonedHttpUsed = false;
        await HttpOverrides.runZoned(
          () async {
            final writerDb = PromptDatabaseService(
              store: InMemoryKeyValueStore(),
              firestoreProvider: () => fakeFirestore,
              defaultUserId: uid,
            );
            final backend = PromptBackendService(
              databaseService: writerDb,
              userId: uid,
              initialChatId: chatId,
              baseUrl: 'http://127.0.0.1:8000',
            );
            addTearDown(backend.dispose);

            final assistantMsg = await backend.submitPrompt(
              'Explain tenancy rules in Nepal',
            );
            expect(zonedHttpUsed, isTrue);
            expect(assistantMsg, isNotNull);
            expect(assistantMsg!.takeaways.length, 2);

            final firestoreDoc = fakeFirestore.store.docs[
                'users/$uid/chats/$chatId/messages/${assistantMsg.id}']!;
            expect(firestoreDoc.containsKey('takeaways'), isFalse);
            expect(firestoreDoc['content'], contains('01. **Written Agreement**'));

            // Fresh PromptDatabaseService with empty InMemoryKeyValueStore reads Firestore & hydrates takeaways
            final readerDb = PromptDatabaseService(
              store: InMemoryKeyValueStore(),
              firestoreProvider: () => fakeFirestore,
              defaultUserId: uid,
            );
            final reloaded = await readerDb.getMessages(chatId, userId: uid);
            expect(reloaded.length, 2);
            expect(reloaded[1].takeaways.length, 2);
            expect(reloaded[1].takeaways[0].code, '01');
            expect(reloaded[1].takeaways[0].highlightTag, 'NPR 20,000');
            expect(reloaded[1].takeaways[1].code, '02');
            expect(reloaded[1].takeaways[1].highlightTag, '35-day notice');
          },
          createHttpClient: (_) {
            zonedHttpUsed = true;
            return _FakeHttpClient(
              onPost: (_, _, _, _) async =>
                  _FakeHttpClientResponse(HttpStatus.ok, backendJson),
            );
          },
        );
      },
    );
  });
}
