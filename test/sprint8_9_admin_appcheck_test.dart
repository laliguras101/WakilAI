import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/admin_backend_service.dart';
import 'package:wakil_ai/services/firebase_bootstrap.dart';
import 'package:wakil_ai/services/gemini_live_service.dart';
import 'package:wakil_ai/services/role_routing_service.dart';
import 'package:wakil_ai/view/dashboard/admin_workspace_screen.dart';

void main() {
  test('AdminTelemetrySnapshot parses live /health payload accurately', () {
    final snap = AdminTelemetrySnapshot.fromJson(
      const <String, dynamic>{
        'status': 'ok',
        'qdrant_connected': true,
        'qdrant_mode': 'remote',
        'qdrant_collection': 'wakil_nepal_laws_local_qwen3_1024',
        'qdrant_points': 53775,
        'bm25_docs': 53775,
        'corpus_documents': 748,
        'embedding_provider': 'torch_local',
        'embedding_model': 'Qwen/Qwen3-Embedding-0.6B',
        'embedding_dim': 1024,
        'llm_default_provider': 'gemini',
        'llm_default_model': 'gemini-4-helium',
        'tavily_configured': false,
        'gemini_configured': true,
        'kilo_configured': false,
        'openai_configured': false,
      },
      healthLatencyMs: 84,
    );

    expect(snap.isOperational, isTrue);
    expect(snap.isIndexSynced, isTrue);
    expect(snap.qdrantPoints, 53775);
    expect(snap.bm25Docs, 53775);
    expect(snap.corpusDocuments, 748);
    expect(snap.activeProvidersCount, 1);
    expect(snap.healthLatencyMs, 84);
  });

  test('FirebaseBootstrapState defaults App Check flag to false in fallback', () {
    final initial = FirebaseBootstrapState.initial();
    expect(initial.isAppCheckActivated, isFalse);
    expect(initial.isLive, isFalse);
  });

  test('RoleRoutingService strictly allows only bhugol.gautam1@gmail.com by default', () {
    final routing = RoleRoutingService();
    expect(routing.isAdminIdentifier('bhugol.gautam1@gmail.com'), isTrue);
    expect(routing.isAdminIdentifier('  BHUGOL.GAUTAM1@GMAIL.COM  '), isTrue);
    expect(routing.isAdminIdentifier('admin@wakil.gov.np'), isFalse);
    expect(routing.isAdminIdentifier('officer@wakil.gov.np'), isFalse);
    expect(routing.isAdminIdentifier('superadmin@gmail.com'), isFalse);
    expect(routing.isAdminIdentifier('citizen@gmail.com'), isFalse);

    final custom = RoleRoutingService(
      allowedAdminEmails: const {'bhugol.gautam1@gmail.com', 'helper@example.com'},
    );
    expect(custom.isAdminIdentifier('helper@example.com'), isTrue);
    expect(custom.isAdminIdentifier('admin@wakil.gov.np'), isFalse);
  });

  testWidgets(
    'AdminWorkspaceScreen wires live telemetry, reindex, upload, search & delete (360dp)',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var reindexCalls = 0;
      var switchedToChat = false;
      String? uploadedFile;
      String? uploadedCategory;
      String? deletedId;

      final docs = <AdminCorpusDocument>[
        const AdminCorpusDocument(
          docId: 'doc_1',
          title: 'Constitution of Nepal 2072',
          category: 'CONSTITUTION',
          language: 'NE',
          chunksCount: 308,
          fileSizeBytes: 512000,
          pageCount: 200,
          status: 'INDEXED',
        ),
        const AdminCorpusDocument(
          docId: 'doc_2',
          title: 'Muluki Dewani Samhita 2074',
          category: 'CODES',
          language: 'NE',
          chunksCount: 721,
          fileSizeBytes: 912000,
          pageCount: 310,
          status: 'INDEXED',
        ),
      ];

      final service = AdminBackendService(
        healthFetcher: () async => AdminTelemetrySnapshot(
          status: 'ok',
          qdrantConnected: true,
          qdrantMode: 'remote',
          qdrantCollection: 'wakil_nepal_laws_local_qwen3_1024',
          qdrantPoints: 53775,
          bm25Docs: 53775,
          corpusDocuments: 748,
          embeddingProvider: 'torch_local',
          embeddingModel: 'Qwen/Qwen3-Embedding-0.6B',
          embeddingDim: 1024,
          llmDefaultProvider: 'gemini',
          llmDefaultModel: 'gemini-4-helium',
          tavilyConfigured: false,
          geminiConfigured: true,
          kiloConfigured: false,
          openaiConfigured: false,
          healthLatencyMs: 65,
          checkedAt: DateTime(2026, 12, 26),
        ),
        corpusFetcher: () async => List<AdminCorpusDocument>.of(docs),
        reindexRunner: () async {
          reindexCalls += 1;
          return const AdminIngestResult(
            status: 'ok',
            chunksIndexed: 53775,
            deduplicated: false,
            message: 'Re-indexed 53,775 chunks.',
          );
        },
        fileUploader: ({
          required String fileName,
          required List<int> bytes,
          required String category,
          String? actName,
          String? language,
          bool forceReindex = false,
        }) async {
          uploadedFile = fileName;
          uploadedCategory = category;
          docs.add(
            AdminCorpusDocument(
              docId: 'doc_3',
              title: fileName,
              category: category,
              language: 'NE',
              chunksCount: 42,
              fileSizeBytes: bytes.length,
              pageCount: 5,
              status: 'INDEXED',
            ),
          );
          return const AdminIngestResult(
            status: 'indexed',
            docId: 'doc_3',
            title: 'gazette_2083.pdf',
            chunksIndexed: 42,
            deduplicated: false,
            message: 'Indexed gazette_2083.pdf (42 chunks).',
          );
        },
        documentDeleter: (docId) async {
          deletedId = docId;
          docs.removeWhere((d) => d.docId == docId);
          return true;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AdminWorkspaceScreen(
            userEmail: 'bhugol.gautam1@gmail.com',
            onSignOut: () {},
            onSwitchToChat: () => switchedToChat = true,
            backendService: service,
            filePicker: ({List<String>? mimeTypes}) async => LiveAttachment(
              name: 'gazette_2083.pdf',
              mimeType: 'application/pdf',
              sizeBytes: 12,
              base64Data: base64Encode(utf8.encode('sample-bytes')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // US-53 live telemetry assertions
      expect(find.text('Qdrant Vectors'), findsOneWidget);
      expect(find.text('53,775'), findsNWidgets(2));
      expect(find.text('BM25 Chunks'), findsOneWidget);
      expect(find.text('gemini-4-helium'), findsNWidgets(2));
      expect(find.text('qdrant: remote'), findsOneWidget);

      // Trigger real re-index
      final syncBtn = find.text('Trigger Index Sync');
      await tester.ensureVisible(syncBtn);
      await tester.tap(syncBtn);
      await tester.pumpAndSettle();
      expect(reindexCalls, 1);
      // Dismiss the floating snackbar so it doesn't sit over the bottom nav bar.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // Switch to Corpus tab (US-54)
      await tester.tap(find.text('Corpus'));
      await tester.pumpAndSettle();
      expect(find.text('Constitution of Nepal 2072'), findsOneWidget);
      expect(find.text('Muluki Dewani Samhita 2074'), findsOneWidget);

      // Select NKP category and upload file
      await tester.tap(find.text('NKP'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('admin_upload_corpus_button')));
      await tester.tap(find.byKey(const Key('admin_upload_corpus_button')));
      await tester.pumpAndSettle();
      expect(uploadedFile, 'gazette_2083.pdf');
      expect(uploadedCategory, 'NKP');
      expect(find.text('gazette_2083.pdf'), findsOneWidget);

      // Search & delete
      await tester.enterText(
        find.byKey(const Key('admin_corpus_search_field')),
        'gazette',
      );
      await tester.pumpAndSettle();
      expect(find.text('Constitution of Nepal 2072'), findsNothing);
      await tester.tap(find.byTooltip('Remove from corpus').first);
      await tester.pumpAndSettle();
      expect(deletedId, 'doc_3');
      await tester.tap(find.byKey(const Key('admin_switch_to_chat_button')));
      await tester.pumpAndSettle();
      expect(switchedToChat, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AdminWorkspaceScreen renders live metrics, Users moderation, and Audit & Config persistence (360dp)',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var savedStrict = false;
      var savedMaintenance = false;
      var pruned = false;
      var citizenSuspended = false;

      final service = AdminBackendService(
        dashboardFetcher: () async => AdminDashboardData(
          health: AdminTelemetrySnapshot(
            status: 'ok',
            qdrantConnected: true,
            qdrantMode: 'remote',
            qdrantCollection: 'wakil_nepal_laws_local_qwen3_1024',
            qdrantPoints: 53775,
            bm25Docs: 53775,
            corpusDocuments: 748,
            embeddingProvider: 'torch_local',
            embeddingModel: 'Qwen/Qwen3-Embedding-0.6B',
            embeddingDim: 1024,
            llmDefaultProvider: 'gemini',
            llmDefaultModel: 'gemini-4-helium',
            geminiKeyPoolSize: 42,
            searxngConfigured: true,
            tavilyConfigured: false,
            geminiConfigured: true,
            kiloConfigured: false,
            openaiConfigured: false,
            healthLatencyMs: 55,
            checkedAt: DateTime(2026, 12, 26),
          ),
          metrics: const AdminMetrics(
            totalUsers: 2,
            allowlistedAdminCount: 1,
            activeUsers24h: 2,
            suspendedUsers: 0,
            totalRequests: 17,
            dailyRequests: 9,
            dailyChats: 6,
            weeklyRequests: 17,
            avgLatencyMs: 142,
            p95LatencyMs: 310,
            errorCount: 1,
            dailyErrorCount: 1,
            errorRatePct: 5.88,
            peakDay: 'Saturday',
            uptimeSeconds: 120,
            weeklyVolume: <AdminDayVolume>[
              AdminDayVolume(dateKey: '2026-12-20', shortDay: 'S', fullDay: 'Sunday', count: 0, ratio: 0.0),
              AdminDayVolume(dateKey: '2026-12-21', shortDay: 'M', fullDay: 'Monday', count: 2, ratio: 0.22),
              AdminDayVolume(dateKey: '2026-12-22', shortDay: 'T', fullDay: 'Tuesday', count: 1, ratio: 0.11),
              AdminDayVolume(dateKey: '2026-12-23', shortDay: 'W', fullDay: 'Wednesday', count: 3, ratio: 0.33),
              AdminDayVolume(dateKey: '2026-12-24', shortDay: 'T', fullDay: 'Thursday', count: 0, ratio: 0.0),
              AdminDayVolume(dateKey: '2026-12-25', shortDay: 'F', fullDay: 'Friday', count: 2, ratio: 0.22),
              AdminDayVolume(dateKey: '2026-12-26', shortDay: 'S', fullDay: 'Saturday', count: 9, ratio: 1.0),
            ],
          ),
          config: AdminRuntimeConfig(
            strictGrounding: savedStrict,
            maintenanceMode: savedMaintenance,
            defaultTemperature: 0.2,
            defaultMaxTokens: 2048,
            retentionDays: 30,
          ),
          recentEvents: const <AdminAuditEvent>[
            AdminAuditEvent(
              id: 1,
              tsIso: '2026-12-26T07:00:00Z',
              code: 'OK',
              title: 'WakilAI API started',
              actorEmail: 'system',
            ),
          ],
        ),
        corpusFetcher: () async => const <AdminCorpusDocument>[],
        usersFetcher: ({required String query, required String status}) async =>
            <AdminObservedUser>[
          const AdminObservedUser(
            uid: 'uid-owner',
            email: 'bhugol.gautam1@gmail.com',
            displayName: 'Bhugol Gautam',
            emailVerified: true,
            accountStatus: 'ADMIN',
            isAdmin: true,
            suspended: false,
            requestCount: 11,
            chatCount: 5,
          ),
          AdminObservedUser(
            uid: 'uid-c1',
            email: 'citizen@example.com',
            displayName: 'Citizen One',
            emailVerified: true,
            accountStatus: citizenSuspended ? 'SUSPENDED' : 'ACTIVE',
            isAdmin: false,
            suspended: citizenSuspended,
            requestCount: 6,
            chatCount: 1,
          ),
        ],
        userUpdater: ({required String uid, bool? suspended, String? note}) async {
          citizenSuspended = suspended ?? false;
          return AdminObservedUser(
            uid: uid,
            email: 'citizen@example.com',
            displayName: 'Citizen One',
            emailVerified: true,
            accountStatus: citizenSuspended ? 'SUSPENDED' : 'ACTIVE',
            isAdmin: false,
            suspended: citizenSuspended,
            requestCount: 6,
            chatCount: 1,
          );
        },
        configUpdater: (patch) async {
          savedStrict = patch['strict_grounding'] == true;
          savedMaintenance = patch['maintenance_mode'] == true;
          return AdminRuntimeConfig.fromJson(patch);
        },
        logPruner: () async {
          pruned = true;
          return const <String, dynamic>{
            'deleted_api_events': 0,
            'deleted_audit_events': 0,
          };
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AdminWorkspaceScreen(
            userEmail: 'bhugol.gautam1@gmail.com',
            onSignOut: () {},
            backendService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Observed Users'), findsOneWidget);
      expect(find.text('142'), findsOneWidget);
      expect(find.textContaining('past 7 days (live SQLite)'), findsOneWidget);
      expect(find.textContaining('42 keys'), findsOneWidget);
      expect(find.textContaining('SearXNG: on'), findsOneWidget);

      // Users tab: suspend citizen
      await tester.tap(find.text('Users'));
      await tester.pumpAndSettle();
      expect(find.text('Citizen One'), findsOneWidget);
      await tester.tap(find.text('Suspend'));
      await tester.pumpAndSettle();
      expect(citizenSuspended, isTrue);
      // Let floating toast dismiss before tapping bottom nav tab.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // Audit & Config tab: toggle switches, save, prune
      await tester.tap(find.text('Audit & Config'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('admin_strict_grounding_switch')),
      );
      await tester.tap(find.byKey(const Key('admin_strict_grounding_switch')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('admin_save_config_button')));
      await tester.tap(find.byKey(const Key('admin_save_config_button')));
      await tester.pumpAndSettle();
      expect(savedStrict, isTrue);
      await tester.ensureVisible(find.byKey(const Key('admin_prune_logs_button')));
      await tester.tap(find.byKey(const Key('admin_prune_logs_button')));
      await tester.pumpAndSettle();
      expect(pruned, isTrue);
      expect(find.textContaining('WakilAI API started'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
