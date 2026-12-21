import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/main.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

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
    final copied = Map<String, dynamic>.from(data);
    _store.docs[path] = copied;
    _store.ops.add(_FirestoreOp('set', path, copied));
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    final existing = Map<String, dynamic>.from(
      _store.docs[path] ?? <String, dynamic>{},
    );
    final updateCopy = <String, dynamic>{};
    data.forEach((key, value) {
      final keyStr = key.toString();
      existing[keyStr] = value;
      updateCopy[keyStr] = value;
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
  group('ChatHistoryService unit & Firestore contract tests', () {
    test(
      'sanitizeId and deterministicUidFor enforce firestore.rules isValidId',
      () {
        final validPattern = RegExp(r'^[a-zA-Z0-9_\-]+$');

        final sanitizedEmail = ChatHistoryService.sanitizeId(
          'bhugol.gautam1@gmail.com',
        );
        expect(validPattern.hasMatch(sanitizedEmail), isTrue);
        expect(sanitizedEmail.length, inInclusiveRange(1, 128));

        final sanitizedPhone = ChatHistoryService.sanitizeId('+977 9841234567');
        expect(validPattern.hasMatch(sanitizedPhone), isTrue);

        final emptyFallback = ChatHistoryService.sanitizeId('   ');
        expect(emptyFallback, 'wakil_user');
        expect(validPattern.hasMatch(emptyFallback), isTrue);

        final uid = ChatHistoryService.deterministicUidFor(
          'bhugol.gautam1@gmail.com',
        );
        expect(uid, startsWith('local_'));
        expect(validPattern.hasMatch(uid), isTrue);
      },
    );

    test(
      'Firestore schema, parent-existence gate, and 9-key settings/preferences',
      () async {
        final fakeFirestore = _FakeFirebaseFirestore();
        final store = InMemoryKeyValueStore();
        final service = ChatHistoryService(
          firestoreOverride: fakeFirestore,
          localStore: store,
          queryResponder: ({required query, required history, required language}) async {
            return (
              answer: 'Grounded response for: $query ($language)',
              citations: const <String>['Muluki Dewani Samhita 2074, Sec. 383'],
              language: language,
            );
          },
        );

        const uid = 'uid_bhugol_1';
        final turn = await service.appendTurn(
          uid,
          '',
          'Analyze a residential tenancy agreement in Nepal',
          language: 'EN',
        );

        final chatDocPath = 'users/$uid/chats/${turn.thread.id}';
        final userMsgPath = '$chatDocPath/messages/${turn.userMessage.id}';
        final assistantMsgPath =
            '$chatDocPath/messages/${turn.assistantMessage.id}';

        // Parent gate: parent chat doc set must precede both message sets.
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

        // Exact 7 keys on ChatSession (no `id` key).
        final chatData = fakeFirestore.store.docs[chatDocPath]!;
        expect(
          chatData.keys.toSet(),
          equals(<String>{
            'userId',
            'title',
            'lastMessage',
            'pinned',
            'language',
            'createdAt',
            'updatedAt',
          }),
        );
        expect(chatData.containsKey('id'), isFalse);
        expect(chatData['userId'], uid);
        expect(chatData['language'], 'EN');

        // Exact 9 keys on ChatMessage.
        final msgOp = fakeFirestore.store.ops.firstWhere(
          (op) => op.type == 'set' && op.path == assistantMsgPath,
        );
        expect(
          msgOp.payload!.keys.toSet(),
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
        expect(msgOp.payload!['chatId'], turn.thread.id);
        expect(msgOp.payload!['sender'], 'ASSISTANT');
        expect(msgOp.payload!['citations'], <String>[
          'Muluki Dewani Samhita 2074, Sec. 383',
        ]);

        // Pin, rename, and delete respect allowed update keys and clean up.
        await service.togglePin(uid, turn.thread.id);
        final pinOp = fakeFirestore.store.ops.lastWhere(
          (op) => op.type == 'update' && op.path == chatDocPath,
        );
        expect(
          pinOp.payload!.keys.toSet(),
          equals(<String>{'pinned', 'updatedAt'}),
        );
        expect(pinOp.payload!['pinned'], isTrue);

        await service.renameThread(uid, turn.thread.id, 'Tenancy Review');
        final renameOp = fakeFirestore.store.ops.lastWhere(
          (op) => op.type == 'update' && op.path == chatDocPath,
        );
        expect(
          renameOp.payload!.keys.toSet(),
          equals(<String>{'title', 'updatedAt'}),
        );
        expect(renameOp.payload!['title'], 'Tenancy Review');

        // Language preferences: create writes all 9 SystemConfig keys, then update patches only preferredLanguage & updatedAt.
        await service.savePreferredLanguage(uid, 'NP');
        const prefPath = 'users/$uid/settings/preferences';
        final prefCreate = fakeFirestore.store.ops.firstWhere(
          (op) => op.type == 'set' && op.path == prefPath,
        );
        expect(
          prefCreate.payload!.keys.toSet(),
          equals(<String>{
            'userId',
            'systemPrompt',
            'foundationModel',
            'temperature',
            'maxOutputTokens',
            'preferredLanguage',
            'disclaimerAccepted',
            'createdAt',
            'updatedAt',
          }),
        );
        expect(prefCreate.payload!['preferredLanguage'], 'NP');

        await service.savePreferredLanguage(uid, 'EN');
        final prefUpdate = fakeFirestore.store.ops.lastWhere(
          (op) => op.type == 'update' && op.path == prefPath,
        );
        expect(
          prefUpdate.payload!.keys.toSet(),
          equals(<String>{'preferredLanguage', 'updatedAt'}),
        );
        expect(prefUpdate.payload!['preferredLanguage'], 'EN');

        // Delete removes child message docs and parent chat doc.
        await service.deleteThread(uid, turn.thread.id);
        expect(fakeFirestore.store.docs.containsKey(userMsgPath), isFalse);
        expect(fakeFirestore.store.docs.containsKey(assistantMsgPath), isFalse);
        expect(fakeFirestore.store.docs.containsKey(chatDocPath), isFalse);
      },
    );

    test(
      'loadThreads sorts pinned first then updatedAt descending & local cache persists',
      () async {
        final sharedStore = InMemoryKeyValueStore();
        final service1 = ChatHistoryService.localFallback(
          localStore: sharedStore,
        );

        const uid = 'uid_sort_test';
        final first = await service1.createThread(uid, title: 'First Inquiry');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final second = await service1.createThread(
          uid,
          title: 'Second Inquiry',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final third = await service1.createThread(uid, title: 'Third Inquiry');

        // Pin the oldest thread -> should move to index 0; unpinned remain descending.
        await service1.togglePin(uid, first.id);

        final service2 = ChatHistoryService.localFallback(
          localStore: sharedStore,
        );
        final threads = await service2.loadThreads(uid);
        expect(threads.map((t) => t.id).toList(), <String>[
          first.id,
          third.id,
          second.id,
        ]);
        expect(threads.first.pinned, isTrue);
      },
    );

    test(
      'FastAPI /api/v1/chat integration parses ChatResponse and falls back offline',
      () async {
        Uri? capturedUri;
        String? capturedMethod;
        ContentType? capturedContentType;
        Map<String, dynamic>? capturedRequest;
        var clientClosed = false;

        HttpClient buildFakeClient({
          required int statusCode,
          required String responseBody,
          Object? throwOnPost,
        }) {
          return _FakeHttpClient(
            onPost: (uri, method, headers, body) async {
              if (throwOnPost != null) {
                throw throwOnPost;
              }
              capturedUri = uri;
              capturedMethod = method;
              capturedContentType = headers.contentType;
              capturedRequest = jsonDecode(body) as Map<String, dynamic>;
              return _FakeHttpClientResponse(statusCode, responseBody);
            },
            onClose: () => clientClosed = true,
          );
        }

        final mockResponseJson = jsonEncode(<String, dynamic>{
          'answer':
              'Written tenancy contracts are governed by Muluki Dewani Samhita 2074.',
          'language': 'EN',
          'citations': <Map<String, dynamic>>[
            <String, dynamic>{
              'doc_id': 'muluki_dewani_2074',
              'act_name': 'Muluki Dewani Samhita 2074',
              'citation_label': 'Muluki Dewani Samhita 2074, Sec. 386',
            },
            <String, dynamic>{
              'doc_id': 'muluki_dewani_2074',
              'act_name': 'Muluki Dewani Samhita 2074',
              'citation_label': 'Muluki Dewani Samhita 2074, Sec. 386',
            },
          ],
        });

        final liveBackendService = ChatHistoryService(
          localStore: InMemoryKeyValueStore(),
          backendBaseUrl: 'http://127.0.0.1:8000/',
          httpClientFactory: () => buildFakeClient(
            statusCode: HttpStatus.ok,
            responseBody: mockResponseJson,
          ),
        );
        final turn1 = await liveBackendService.appendTurn(
          'uid_http',
          '',
          'House rent notice period?',
          language: 'EN',
        );
        expect(capturedUri.toString(), 'http://127.0.0.1:8000/api/v1/chat');
        expect(capturedMethod, 'POST');
        expect(capturedContentType?.mimeType, ContentType.json.mimeType);
        expect(capturedRequest, isNotNull);
        expect(capturedRequest!['query'], 'House rent notice period?');
        expect(capturedRequest!['language'], 'EN');
        expect(capturedRequest!['use_rag'], isTrue);
        expect(capturedRequest!['web_search'], 'auto');
        expect(clientClosed, isTrue);
        expect(
          turn1.assistantMessage.content,
          contains('Muluki Dewani Samhita 2074'),
        );
        expect(
          turn1.assistantMessage.citations,
          equals(<String>['Muluki Dewani Samhita 2074, Sec. 386']),
        );

        // Second turn verifies lowercase history roles (`user` / `assistant`).
        await liveBackendService.appendTurn(
          'uid_http',
          turn1.thread.id,
          'What about security deposit?',
          language: 'EN',
        );
        final sentHistory = capturedRequest!['history'] as List<dynamic>;
        expect(sentHistory.length, 2);
        expect((sentHistory[0] as Map<String, dynamic>)['role'], 'user');
        expect((sentHistory[1] as Map<String, dynamic>)['role'], 'assistant');

        // Default production path (no httpClientFactory) uses dart:io HttpClient().
        var defaultHttpOverridesCalled = false;
        await HttpOverrides.runZoned(
          () async {
            final defaultClientService = ChatHistoryService(
              localStore: InMemoryKeyValueStore(),
              backendBaseUrl: 'http://127.0.0.1:8000',
            );
            final zonedTurn = await defaultClientService.appendTurn(
              'uid_zoned',
              '',
              'House rent notice period?',
              language: 'EN',
            );
            expect(defaultHttpOverridesCalled, isTrue);
            expect(
              zonedTurn.assistantMessage.content,
              contains('Muluki Dewani Samhita 2074'),
            );
          },
          createHttpClient: (_) {
            defaultHttpOverridesCalled = true;
            return buildFakeClient(
              statusCode: HttpStatus.ok,
              responseBody: mockResponseJson,
            );
          },
        );

        // HTTP 503 response surfaces a real backend error (no fabricated reply).
        final unavailableService = ChatHistoryService(
          localStore: InMemoryKeyValueStore(),
          backendBaseUrl: 'http://127.0.0.1:8000',
          httpClientFactory: () => buildFakeClient(
            statusCode: HttpStatus.serviceUnavailable,
            responseBody: '{"detail":"unavailable"}',
          ),
        );
        await expectLater(
          unavailableService.appendTurn(
            'uid_503',
            '',
            'House rent notice period?',
            language: 'EN',
          ),
          throwsA(isA<LegalBackendUnavailableException>()),
        );
        expect(await unavailableService.loadThreads('uid_503'), isEmpty);
        expect(await unavailableService.loadMessages('uid_503', 'chat_missing'), isEmpty);

        // SocketException / unreachable backend surfaces an error and persists no turn.
        final offlineService = ChatHistoryService(
          localStore: InMemoryKeyValueStore(),
          backendBaseUrl: 'http://127.0.0.1:1',
          operationTimeout: const Duration(milliseconds: 250),
          httpClientFactory: () => buildFakeClient(
            statusCode: HttpStatus.serviceUnavailable,
            responseBody: '',
            throwOnPost: const SocketException('Connection refused'),
          ),
        );
        await expectLater(
          offlineService.appendTurn(
            'uid_offline',
            '',
            'नेपालमा घरबहाल सम्झौता',
            language: 'NP',
          ),
          throwsA(isA<LegalBackendUnavailableException>()),
        );
        expect(await offlineService.loadThreads('uid_offline'), isEmpty);
      },
    );

    test(
      'US-21: loadPreferredLanguage normalizes EN/NP aliases, rejects unknown strings, and savePreferredLanguage respects disclaimerAccepted & all 9 SystemConfig keys',
      () async {
        final fakeFirestore = _FakeFirebaseFirestore();
        final store = InMemoryKeyValueStore();
        final service = ChatHistoryService(
          firestoreOverride: fakeFirestore,
          localStore: store,
          queryResponder: ({required query, required history, required language}) async {
            return (
              answer: 'मुलुकी देवानी संहिता, २०७४ अनुसार भाडा र धरौटी नियम लागू हुन्छ।',
              citations: const <String>['मुलुकी देवानी संहिता, २०७४, दफा ३८६'],
              language: language,
            );
          },
        );

        // Firestore aliases ('ne', 'ने', 'Nepali', 'english') normalize to 'NP' / 'EN'.
        for (final entry in <String, String>{
          'ne': 'NP',
          'NP': 'NP',
          'ने': 'NP',
          'Nepali': 'NP',
          'नेपाली': 'NP',
          'english': 'EN',
        }.entries) {
          final uid = 'uid_alias_${entry.key.hashCode}';
          fakeFirestore.store.docs['users/$uid/settings/preferences'] =
              <String, dynamic>{
            'userId': uid,
            'preferredLanguage': entry.key,
          };
          expect(await service.loadPreferredLanguage(uid), entry.value);
        }

        // Unrecognized or missing values return null (both Firestore & local store).
        const unknownUid = 'uid_unknown_lang';
        fakeFirestore.store.docs['users/$unknownUid/settings/preferences'] =
            <String, dynamic>{
          'userId': unknownUid,
          'preferredLanguage': 'FR',
        };
        await store.write('wakil.prefs.language.$unknownUid', 'es-ES');
        expect(await service.loadPreferredLanguage(unknownUid), isNull);
        expect(await service.loadLocalPreferredLanguage(unknownUid), isNull);

        // savePreferredLanguage respects disclaimerAccepted and creates all 9 SystemConfig keys.
        const saveUid = 'uid_disclaimer_false';
        final saved = await service.savePreferredLanguage(
          saveUid,
          'ने',
          disclaimerAccepted: false,
        );
        expect(saved, 'NP');
        final doc =
            fakeFirestore.store.docs['users/$saveUid/settings/preferences']!;
        expect(
          doc.keys.toSet(),
          equals(<String>{
            'userId',
            'systemPrompt',
            'foundationModel',
            'temperature',
            'maxOutputTokens',
            'preferredLanguage',
            'disclaimerAccepted',
            'createdAt',
            'updatedAt',
          }),
        );
        expect(doc['preferredLanguage'], 'NP');
        expect(doc['disclaimerAccepted'], isFalse);

        // Explicit language='NP' produces localized Nepali response even for English query.
        final npTurn = await service.appendTurn(
          saveUid,
          '',
          'Analyze a residential tenancy agreement in Nepal',
          language: 'NP',
        );
        expect(npTurn.thread.language, 'NP');
        expect(npTurn.assistantMessage.content, contains('मुलुकी देवानी'));
        expect(
          npTurn.assistantMessage.citations.first,
          contains('मुलुकी देवानी संहिता'),
        );
      },
    );
  });

  group('Sprint 3 Workspace Widget & Integration Tests (US-16, 19, 20, 21)', () {
    Future<void> configureViewport(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    testWidgets(
      'US-16: 3 starter cards autofill prompt bar, submit persists & reloads thread',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(390, 844));
        final sharedStore = InMemoryKeyValueStore();
        ChatQueryResponder us16Responder = ({
          required query,
          required history,
          required language,
        }) async {
          return (
            answer:
                'Under Muluki Dewani Samhita 2074, residential tenancy agreements require written notice.',
            citations: const <String>['Muluki Dewani Samhita 2074, Sec. 386'],
            language: language,
          );
        };
        final service1 = ChatHistoryService.localFallback(
          localStore: sharedStore,
          queryResponder: us16Responder,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              chatHistoryService: service1,
            ),
          ),
        );
        await tester.pumpAndSettle();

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

        // Closed drawer keeps exactly one TextField in widget tree.
        expect(find.byType(TextField), findsOneWidget);

        const card0Text = 'Analyze a residential tenancy agreement in Nepal';
        await tester.tap(find.byKey(const Key('starter_suggestion_card_0')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('us17_floating_prompt_capsule')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('us17_script_badge')), findsOneWidget);

        final queryField = tester.widget<TextField>(
          find.byKey(const Key('us17_prompt_text_field')),
        );
        expect(queryField.controller?.text, card0Text);

        await tester.tap(find.byKey(const Key('us17_send_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);
        expect(find.text(card0Text), findsWidgets);
        expect(find.textContaining('Muluki Dewani Samhita'), findsWidgets);

        // Reload workspace with fresh service instance backed by same store.
        final service2 = ChatHistoryService.localFallback(
          localStore: sharedStore,
          queryResponder: us16Responder,
        );
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('reloaded_workspace'),
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              chatHistoryService: service2,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();

        final drawerThreadTitle = find.descendant(
          of: find.byType(Drawer),
          matching: find.textContaining('Analyze a residential tenancy'),
        );
        expect(drawerThreadTitle, findsOneWidget);

        await tester.tap(drawerThreadTitle);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);
        final reloadedUserMsgFinder = find.descendant(
          of: find.byKey(const Key('chat_thread_list')),
          matching: find.text(card0Text, skipOffstage: false),
          skipOffstage: false,
        );
        await tester.ensureVisible(reloadedUserMsgFinder);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('chat_thread_list')),
            matching: find.text(card0Text),
          ),
          findsOneWidget,
        );
        final reloadedAssistantFinder = find.descendant(
          of: find.byKey(const Key('chat_thread_list')),
          matching: find.textContaining(
            'Muluki Dewani Samhita',
            skipOffstage: false,
          ),
          skipOffstage: false,
        );
        await tester.ensureVisible(reloadedAssistantFinder.first);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('chat_thread_list')),
            matching: find.textContaining('Muluki Dewani Samhita'),
          ),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'US-19: Drawer + New Legal Inquiry pill resets active chat & search filters Pinned and Recent threads',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(390, 844));
        final service = ChatHistoryService.localFallback(
          queryResponder: ({required query, required history, required language}) async {
            final isNp = language == 'NP';
            return (
              answer: isNp
                  ? 'मुलुकी देवानी संहिता, २०७४ अनुसार घरबहाल र धरौटी नियम लागू हुन्छ।'
                  : 'Companies Act 2063 governs private company registration in Nepal.',
              citations: isNp
                  ? const <String>['मुलुकी देवानी संहिता, २०७४']
                  : const <String>['Companies Act 2063, Sec. 5'],
              language: isNp ? 'NP' : 'EN',
            );
          },
        );
        const uid = 'uid_us19';

        final pinned = await service.createThread(
          uid,
          title: 'Cybercrime Bail Petition',
        );
        await service.appendTurn(
          uid,
          pinned.id,
          'Cybercrime Bail Petition',
          assistantResponse: 'Electronic Transactions Act Sec. 47 guidance.',
        );
        await service.togglePin(uid, pinned.id);

        final recent = await service.createThread(
          uid,
          title: 'Tenancy Deposit Dispute',
        );
        await service.appendTurn(
          uid,
          recent.id,
          'Tenancy Deposit Dispute',
          assistantResponse: 'Muluki Dewani Samhita House Rent rules.',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: uid,
              chatHistoryService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open drawer and tap pinned thread to make it active.
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(Key('chat_thread_tile_${pinned.id}')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);
        expect(
          find.textContaining('Electronic Transactions Act Sec. 47 guidance.'),
          findsOneWidget,
        );

        // Open drawer again: test keyword search across both Pinned & Recent.
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('drawer_pinned_section')), findsOneWidget);
        expect(find.byKey(const Key('drawer_recent_section')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('drawer_chat_search_input')),
          'Tenancy',
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(Key('chat_thread_tile_${recent.id}')),
          findsOneWidget,
        );
        expect(find.byKey(Key('chat_thread_tile_${pinned.id}')), findsNothing);

        await tester.enterText(
          find.byKey(const Key('drawer_chat_search_input')),
          'Cybercrime',
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(Key('chat_thread_tile_${pinned.id}')),
          findsOneWidget,
        );
        expect(find.byKey(Key('chat_thread_tile_${recent.id}')), findsNothing);

        // Tap + New Legal Inquiry pill -> resets workspace to empty starter view & closes drawer.
        await tester.tap(find.byKey(const Key('new_legal_inquiry_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsNothing);
        expect(
          find.byKey(const Key('starter_suggestion_card_0')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'US-20: Pinned/Recent 3-dot Pin, Rename dialog, Delete active thread & WakilApp integration',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(800, 600));
        final service = ChatHistoryService.localFallback(
          queryResponder: ({required query, required history, required language}) async {
            final isNp = language == 'NP';
            return (
              answer: isNp
                  ? 'मुलुकी देवानी संहिता, २०७४ अनुसार घरबहाल र धरौटी नियम लागू हुन्छ।'
                  : 'Companies Act 2063 governs private company registration in Nepal.',
              citations: isNp
                  ? const <String>['मुलुकी देवानी संहिता, २०७४']
                  : const <String>['Companies Act 2063, Sec. 5'],
              language: isNp ? 'NP' : 'EN',
            );
          },
        );
        const uid = 'uid_us20';

        final threadA = await service.createThread(
          uid,
          title: 'Property Inheritance Claim',
        );
        await service.appendTurn(
          uid,
          threadA.id,
          'Property Inheritance Claim',
          assistantResponse: 'Equal coparcenary shares under Muluki Dewani.',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: uid,
              chatHistoryService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open drawer and tap threadA to make it active.
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(Key('chat_thread_tile_${threadA.id}')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);

        // Open drawer, open 3-dot menu -> Pin.
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(Key('chat_menu_${threadA.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pin'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('drawer_pinned_section')), findsOneWidget);

        // 3-dot menu -> Rename via dialog.
        await tester.tap(find.byKey(Key('chat_menu_${threadA.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('rename_chat_input')),
          'Ancestral Partition Deed',
        );
        await tester.tap(find.byKey(const Key('rename_chat_confirm_button')));
        await tester.pumpAndSettle();

        expect(find.text('Ancestral Partition Deed'), findsWidgets);

        // 3-dot menu -> Delete active thread -> deletes & resets main view to starter state.
        await tester.tap(find.byKey(Key('chat_menu_${threadA.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(find.byKey(Key('chat_thread_tile_${threadA.id}')), findsNothing);
        Navigator.of(tester.element(find.byType(Drawer))).pop();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsNothing);
        expect(
          find.byKey(const Key('starter_suggestion_card_0')),
          findsOneWidget,
        );

        // WakilApp end-to-end wiring smoke check.
        final authService = AuthService.localFallback();
        addTearDown(authService.dispose);
        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.mainWorkspace,
            authService: authService,
            chatHistoryService: service,
          ),
        );
        await tester.pumpAndSettle();

        final card2Finder = find.byKey(
          const Key('starter_suggestion_card_2'),
        );
        await tester.ensureVisible(card2Finder);
        await tester.pumpAndSettle();
        await tester.tap(card2Finder);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_send_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);
        expect(find.textContaining('Companies Act 2063'), findsWidgets);

        // Header New Chat resets view, then US-17 Live Voice submits via ChatHistoryService.
        await tester.tap(find.byKey(const Key('us17_new_chat_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_live_voice_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('घरबहाल धरौटी नियम'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_live_voice_submit_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('chat_thread_list')), findsOneWidget);
        final voiceBadgeFinder = find.descendant(
          of: find.byKey(const Key('chat_thread_list')),
          matching: find.text('VOICE', skipOffstage: false),
          skipOffstage: false,
        );
        await tester.ensureVisible(voiceBadgeFinder);
        await tester.pumpAndSettle();
        expect(find.text('VOICE'), findsOneWidget);
        final nepaliReplyFinder = find.descendant(
          of: find.byKey(const Key('chat_thread_list')),
          matching: find.textContaining('मुलुकी देवानी', skipOffstage: false),
          skipOffstage: false,
        );
        await tester.ensureVisible(nepaliReplyFinder.first);
        await tester.pumpAndSettle();
        expect(find.textContaining('मुलुकी देवानी'), findsWidgets);
      },
    );

    for (final vp in <Size>[const Size(390, 844), const Size(800, 600)]) {
      testWidgets(
        'US-21: EN / ने drawer toggle updates UI labels immediately & persists (${vp.width.toInt()}x${vp.height.toInt()})',
        (WidgetTester tester) async {
          await configureViewport(tester, vp);
          final sharedStore = InMemoryKeyValueStore();
          final service1 = ChatHistoryService.localFallback(
            localStore: sharedStore,
          );
          String? notifiedLanguage;

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'bhugol.gautam1@gmail.com',
                userId: 'uid_lang_test',
                chatHistoryService: service1,
                onLanguageChanged: (lang) => notifiedLanguage = lang,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Namaste, User'), findsOneWidget);
          expect(find.text('SUGGESTED TOPICS'), findsOneWidget);

          // Open drawer and verify EN/ने pill + Sign Out are visible with zero overflow.
          await tester.tap(find.byTooltip('Workspace Menu'));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('language_toggle_pill')), findsOneWidget);
          expect(find.text('Sign Out'), findsOneWidget);

          await tester.tap(find.byKey(const Key('lang_option_np')));
          await tester.pumpAndSettle();

          expect(notifiedLanguage, 'NP');
          expect(find.text('+ नयाँ कानुनी जिज्ञासा'), findsOneWidget);
          expect(find.text('साइन आउट'), findsOneWidget);

          // Close drawer and check main workspace labels switched to Nepali.
          Navigator.of(tester.element(find.byType(Drawer))).pop();
          await tester.pumpAndSettle();

          expect(find.text('नमस्ते, प्रयोगकर्ता'), findsOneWidget);
          expect(find.text('सुझाव गरिएका विषयहरू'), findsOneWidget);
          expect(
            find.text('नेपालमा आवासीय घरबहाल सम्झौताको विश्लेषण गर्नुहोस्'),
            findsOneWidget,
          );

          // Reload screen with fresh service sharing store -> Nepali persists.
          final service2 = ChatHistoryService.localFallback(
            localStore: sharedStore,
          );
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('reloaded_lang_${vp.width.toInt()}'),
              home: MainWorkspaceScreen(
                userIdentifier: 'bhugol.gautam1@gmail.com',
                userId: 'uid_lang_test',
                chatHistoryService: service2,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('नमस्ते, प्रयोगकर्ता'), findsOneWidget);

          // Toggle back to EN.
          expect(find.byTooltip('कार्यक्षेत्र मेनु'), findsOneWidget);
          await tester.tap(find.byKey(const Key('workspace_menu_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('lang_option_en')));
          await tester.pumpAndSettle();
          expect(find.text('Sign Out'), findsOneWidget);
          Navigator.of(tester.element(find.byType(Drawer))).pop();
          await tester.pumpAndSettle();
          expect(find.byTooltip('Workspace Menu'), findsOneWidget);
        },
      );
    }

    testWidgets(
      'US-21: Figma #EEEEEF language pill, drawer profile identity row, Nepali आवाज badge, and Nepali rename validation',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(390, 844));
        final service = ChatHistoryService.localFallback(
          queryResponder: ({required query, required history, required language}) async {
            final isNp = language == 'NP';
            return (
              answer: isNp
                  ? 'मुलुकी देवानी संहिता, २०७४ अनुसार घरबहाल र धरौटी नियम लागू हुन्छ।'
                  : 'Muluki Civil Code 2074, Sec. 391 applies to tenancy deposits.',
              citations: isNp
                  ? const <String>['मुलुकी देवानी संहिता, २०७४']
                  : const <String>['Muluki Civil Code 2074, Sec. 391'],
              language: isNp ? 'NP' : 'EN',
            );
          },
        );
        const uid = 'uid_us21_ui_details';

        final thread = await service.createThread(
          uid,
          title: 'Tenancy Deposit Inquiry',
        );
        await service.appendTurn(
          uid,
          thread.id,
          'Tenancy Deposit Inquiry',
          assistantResponse: 'Muluki Civil Code Sec. 391 applies.',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'bhugol.gautam1@gmail.com',
              userId: uid,
              chatHistoryService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open drawer: verify Figma #EEEEEF surfaceContainer pill & drawer profile identity row.
        await tester.tap(find.byKey(const Key('workspace_menu_button')));
        await tester.pumpAndSettle();

        final pillContainer = tester.widget<Container>(
          find.byKey(const Key('language_toggle_pill')),
        );
        final pillDecoration = pillContainer.decoration! as BoxDecoration;
        expect(pillDecoration.color, AppColors.surfaceContainer);
        expect(pillDecoration.color, const Color(0xFFEDF0F4));

        final profileRow = find.byKey(const Key('drawer_user_profile_row'));
        expect(profileRow, findsOneWidget);
        expect(
          find.descendant(of: profileRow, matching: find.text('BG')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: profileRow,
            matching: find.text('bhugol.gautam1@gmail.com'),
          ),
          findsOneWidget,
        );

        // Switch to Nepali and verify _RenameThreadDialog blank-title validation.
        await tester.tap(find.byKey(const Key('lang_option_np')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(Key('chat_menu_${thread.id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('नाम बदल्नुहोस्'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byKey(const Key('rename_chat_input')), '   ');
        await tester.tap(find.byKey(const Key('rename_chat_confirm_button')));
        await tester.pumpAndSettle();
        expect(find.text('कृपया शीर्षक लेख्नुहोस्'), findsOneWidget);

        await tester.tap(find.byKey(const Key('rename_chat_cancel_button')));
        await tester.pumpAndSettle();

        // Close drawer & submit Live Voice in Nepali mode -> bubble shows 'आवाज' while sender stays 'VOICE'.
        Navigator.of(tester.element(find.byType(Drawer))).pop();
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('us17_live_voice_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('us17_live_voice_submit_button')));
        await tester.pumpAndSettle();

        final nepaliVoiceBadgeFinder = find.descendant(
          of: find.byKey(const Key('chat_thread_list')),
          matching: find.text('आवाज', skipOffstage: false),
          skipOffstage: false,
        );
        await tester.ensureVisible(nepaliVoiceBadgeFinder);
        await tester.pumpAndSettle();
        expect(nepaliVoiceBadgeFinder, findsOneWidget);
        expect(
          find.text('VOICE', skipOffstage: false),
          findsNothing,
        );

        final threads = await service.loadThreads(uid);
        final latestThread = threads.firstWhere((t) => t.id != thread.id);
        final msgs = await service.loadMessages(uid, latestThread.id);
        expect(msgs.first.sender, 'VOICE');
      },
    );

    testWidgets(
      'US-21: MainWorkspaceScreen syncs PromptBackendService.preferredLanguage across init, didUpdateWidget, and toggle',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(800, 600));
        final chatService = ChatHistoryService.localFallback();
        final db = PromptDatabaseService(
          store: InMemoryKeyValueStore(),
          firestoreProvider: () => null,
          defaultUserId: 'uid_sync',
        );
        final backend1 = PromptBackendService(
          databaseService: db,
          userId: 'uid_sync',
        );
        addTearDown(backend1.dispose);

        var activeLanguage = 'NP';
        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'sync@wakil.np',
              userId: 'uid_sync',
              initialLanguage: activeLanguage,
              onLanguageChanged: (lang) => activeLanguage = lang,
              chatHistoryService: chatService,
              promptBackendService: backend1,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(backend1.preferredLanguage, 'NP');

        // Toggling to EN in drawer immediately updates external PromptBackendService.
        await tester.tap(find.byKey(const Key('workspace_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('lang_option_en')));
        await tester.pumpAndSettle();
        expect(activeLanguage, 'EN');
        expect(backend1.preferredLanguage, 'EN');

        // Rebuild with parent state ('EN') and switch initialLanguage -> 'NP' + swap backend2.
        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'sync@wakil.np',
              userId: 'uid_sync',
              initialLanguage: activeLanguage,
              onLanguageChanged: (lang) => activeLanguage = lang,
              chatHistoryService: chatService,
              promptBackendService: backend1,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final backend2 = PromptBackendService(
          databaseService: db,
          userId: 'uid_sync',
        );
        addTearDown(backend2.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: MainWorkspaceScreen(
              userIdentifier: 'sync@wakil.np',
              userId: 'uid_sync',
              initialLanguage: 'NP',
              onLanguageChanged: (lang) => activeLanguage = lang,
              chatHistoryService: chatService,
              promptBackendService: backend2,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(backend2.preferredLanguage, 'NP');
      },
    );

    testWidgets(
      'US-21: WakilApp sign-out resets UI language to EN and restores per-user language on sign-in',
      (WidgetTester tester) async {
        await configureViewport(tester, const Size(800, 900));
        final sharedStore = InMemoryKeyValueStore();
        final chatService = ChatHistoryService.localFallback(
          localStore: sharedStore,
        );
        final authService = AuthService.localFallback(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
          preferredLanguageResolver: chatService.loadLocalPreferredLanguage,
        );
        addTearDown(authService.dispose);

        await authService.registerWithDetails(
          fullName: 'User One',
          email: 'user1@wakil.np',
          phoneNumber: '9841000001',
          password: 'WakilPass2026!',
        );
        await authService.verifyOtp(otpCode: '742918');
        await authService.signOut();

        await authService.registerWithDetails(
          fullName: 'User Two',
          email: 'user2@wakil.np',
          phoneNumber: '9841000002',
          password: 'WakilPass2026!',
        );
        await authService.verifyOtp(otpCode: '742918');
        await authService.signOut();

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.login,
            authService: authService,
            chatHistoryService: chatService,
          ),
        );
        await tester.pumpAndSettle();

        Future<void> signInAs(String email) async {
          await tester.enterText(
            find.byKey(const Key('email_phone_input')),
            email,
          );
          await tester.enterText(
            find.byKey(const Key('password_input')),
            'WakilPass2026!',
          );
          final submitBtn = find.byKey(const Key('sign_in_submit_button'));
          await tester.ensureVisible(submitBtn);
          await tester.tap(submitBtn);
          await tester.pumpAndSettle();
        }

        // User 1 signs in -> starts in EN, switches to NP.
        await signInAs('user1@wakil.np');
        expect(find.text('Namaste, User'), findsOneWidget);

        await tester.tap(find.byKey(const Key('workspace_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('lang_option_np')));
        await tester.pumpAndSettle();
        expect(find.text('साइन आउट'), findsOneWidget);

        // User 1 signs out -> resets language to EN before User 2 logs in.
        await tester.tap(find.text('साइन आउट'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('email_phone_input')), findsOneWidget);

        // User 2 has no saved language -> starts in EN (no leak from User 1).
        await signInAs('user2@wakil.np');
        expect(find.text('Namaste, User'), findsOneWidget);
        expect(find.text('नमस्ते, प्रयोगकर्ता'), findsNothing);

        // User 2 signs out from the side panel, User 1 signs back in -> User 1's NP preference restores!
        await tester.tap(find.byKey(const Key('workspace_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();

        await signInAs('user1@wakil.np');
        expect(find.text('नमस्ते, प्रयोगकर्ता'), findsOneWidget);
      },
    );
  });
}
