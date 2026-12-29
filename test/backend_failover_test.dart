import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/admin_backend_service.dart';
import 'package:wakil_ai/services/backend_discovery.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/view/dashboard/admin_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    BackendDiscovery.resetForTest();
  });

  test('all servers have equal priority (no Primary/Backup labels) and https registry is validated', () {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>[
        'https://teammate-a.tailnet.ts.net/',
        'http://insecure-public.example.com',
      ],
    );
    expect(BackendDiscovery.nodeLabel('https://homelab.taild48847.ts.net'), 'Homelab');
    expect(BackendDiscovery.nodeLabel('https://desktop-3ep8fpk.taila38ac5.ts.net'), 'Desktop PC');
    final list = BackendDiscovery.candidates();
    expect(list, contains('https://homelab.taild48847.ts.net'));
    expect(list, contains('https://desktop-3ep8fpk.taila38ac5.ts.net'));
    expect(list, contains('https://teammate-a.tailnet.ts.net'));
    expect(list, isNot(contains('http://insecure-public.example.com')));
  });

  test('failoverFrom skips dead primary and falls back to PC then teammate node', () async {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>['https://teammate-a.tailnet.ts.net'],
    );
    final healthy = <String>{
      'https://desktop-3ep8fpk.taila38ac5.ts.net',
      'https://teammate-a.tailnet.ts.net',
    };
    BackendDiscovery.healthProbeOverride = (url, _) async => healthy.contains(url);

    // Primary fails -> should automatically pick desktop-3ep8fpk.
    final second = await BackendDiscovery.failoverFrom(
      'https://homelab.taild48847.ts.net',
      scanLocalNetwork: false,
    );
    expect(second, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(
      PromptBackendService.defaultBackendBaseUrl(),
      'https://desktop-3ep8fpk.taila38ac5.ts.net',
    );
    expect(BackendDiscovery.isCoolingDown('https://homelab.taild48847.ts.net'), isTrue);

    // Secondary also fails -> should automatically jump to teammate node.
    final third = await BackendDiscovery.failoverFrom(
      second!,
      exclude: const <String>{'https://homelab.taild48847.ts.net'},
      scanLocalNetwork: false,
    );
    expect(third, 'https://teammate-a.tailnet.ts.net');
    expect(
      PromptBackendService.defaultBackendBaseUrl(),
      'https://teammate-a.tailnet.ts.net',
    );
  });

  test('isFailoverWorthyError detects 429/502/503/504 and network errors', () {
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 502 Bad Gateway')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 503 Unavailable')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 429 Quota')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const SocketException('refused')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 400 Invalid request')), isFalse);
  });

  test('auto mode selects fastest healthy server by latency and manual mode pins chosen server', () async {
    BackendDiscovery.resetForTest(
      adminCanSwitch: true,
      registryUrls: const <String>['https://teammate-fast.tailnet.ts.net'],
    );
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final map = <String, int?>{
        'https://homelab.taild48847.ts.net': 820,
        'https://desktop-3ep8fpk.taila38ac5.ts.net': 140,
        'https://teammate-fast.tailnet.ts.net': 65,
      };
      final ms = map[url];
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: ms != null,
        latencyMs: ms,
        qdrantPoints: 53775,
        checkedAt: DateTime(2026, 12, 29),
      );
    };

    final probed = await BackendDiscovery.probeAllNodes();
    expect(probed.first.url, 'https://teammate-fast.tailnet.ts.net');
    expect(probed.first.latencyMs, 65);
    expect(probed[1].url, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(probed[2].url, 'https://homelab.taild48847.ts.net');

    final best = await BackendDiscovery.setAutoMode();
    expect(best, 'https://teammate-fast.tailnet.ts.net');
    expect(BackendDiscovery.isAutoMode, isTrue);

    await BackendDiscovery.setManualServer('https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(BackendDiscovery.isAutoMode, isFalse);
    expect(BackendDiscovery.active, 'https://desktop-3ep8fpk.taila38ac5.ts.net');

    // Manual override stays active even though teammate-fast has lower latency.
    final resolved = await BackendDiscovery.discover(scanLocalNetwork: false);
    expect(resolved, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
  });

  testWidgets('AdminWorkspaceScreen server selector lists latencies, switches manually and returns to auto (360dp)', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    BackendDiscovery.resetForTest(
      adminCanSwitch: true,
      registryUrls: const <String>['https://teammate-a.tailnet.ts.net'],
    );
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final latencies = <String, int?>{
        'https://homelab.taild48847.ts.net': 900,
        'https://desktop-3ep8fpk.taila38ac5.ts.net': 120,
        'https://teammate-a.tailnet.ts.net': null,
      };
      final ms = latencies[url];
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: ms != null,
        latencyMs: ms,
        qdrantPoints: ms != null ? 53775 : null,
        checkedAt: DateTime(2026, 12, 29),
      );
    };
    await BackendDiscovery.setAutoMode();

    final fakeAdmin = AdminBackendService(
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
        llmDefaultModel: 'gemini-3-flash-preview',
        tavilyConfigured: false,
        geminiConfigured: true,
        kiloConfigured: false,
        openaiConfigured: false,
        healthLatencyMs: 120,
        checkedAt: DateTime(2026, 12, 29),
      ),
      corpusFetcher: () async => const <AdminCorpusDocument>[],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AdminWorkspaceScreen(
          userEmail: 'bhugol.gautam1@gmail.com',
          onSignOut: () {},
          backendService: fakeAdmin,
          serverNodesProber: () => BackendDiscovery.probeAllNodes(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('admin_server_selector_card')), findsOneWidget);
    expect(find.byKey(const Key('admin_firebase_sync_pill')), findsOneWidget);
    expect(find.text('SQLite-only'), findsOneWidget);
    expect(find.byKey(const Key('admin_corpus_drift_badge')), findsNothing);
    expect(find.text('120 ms'), findsOneWidget);
    expect(find.text('900 ms'), findsOneWidget);
    expect(find.text('Awaiting poll'), findsWidgets);
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(BackendDiscovery.active, 'https://desktop-3ep8fpk.taila38ac5.ts.net');

    // Switch manually to homelab.
    await tester.tap(find.byKey(const Key('admin_server_node_https://homelab.taild48847.ts.net')));
    await tester.pumpAndSettle();
    expect(BackendDiscovery.isAutoMode, isFalse);
    expect(BackendDiscovery.active, 'https://homelab.taild48847.ts.net');
    expect(find.text('MANUAL'), findsOneWidget);

    // Switch back to Auto (Best Latency) -> jumps back to 120 ms Desktop PC.
    await tester.tap(find.byKey(const Key('admin_server_auto_mode_button')));
    await tester.pumpAndSettle();
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(BackendDiscovery.active, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(find.text('AUTO'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AdminWorkspaceScreen shows CORPUS DRIFT badge when healthy nodes differ and Firebase Sync ON', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    BackendDiscovery.resetForTest();
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final isHomelab = url.contains('homelab');
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: true,
        latencyMs: isHomelab ? 200 : 80,
        qdrantPoints: 53775,
        corpusVersion: isHomelab ? 'aaa111222333' : 'bbb444555666',
        checkedAt: DateTime(2026, 12, 29),
      );
    };
    await BackendDiscovery.setAutoMode();

    final fakeAdmin = AdminBackendService(
      dashboardFetcher: () async => AdminDashboardData(
        health: AdminTelemetrySnapshot(
          status: 'ok',
          qdrantConnected: true,
          qdrantMode: 'remote',
          qdrantCollection: 'wakil_nepal_laws_local_qwen3_1024',
          qdrantPoints: 53775,
          bm25Docs: 53775,
          corpusDocuments: 748,
          nodeId: 'desktop-node',
          corpusVersion: 'bbb444555666',
          embeddingProvider: 'torch_local',
          embeddingModel: 'Qwen/Qwen3-Embedding-0.6B',
          embeddingDim: 1024,
          llmDefaultProvider: 'gemini',
          llmDefaultModel: 'gemini-3-flash-preview',
          tavilyConfigured: false,
          geminiConfigured: true,
          kiloConfigured: false,
          openaiConfigured: false,
          healthLatencyMs: 80,
          checkedAt: DateTime(2026, 12, 29),
        ),
        metrics: const AdminMetrics(clusterSynced: true),
        config: const AdminRuntimeConfig(),
        recentEvents: const <AdminAuditEvent>[],
        firebaseStateSyncEnabled: true,
        firebaseStateSyncNote: 'Cluster Firestore sync active',
        nodeId: 'desktop-node',
        corpusVersion: 'bbb444555666',
      ),
      corpusFetcher: () async => const <AdminCorpusDocument>[],
      usersFetcher: ({String query = '', String status = 'all'}) async =>
          const <AdminObservedUser>[],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AdminWorkspaceScreen(
          userEmail: 'bhugol.gautam1@gmail.com',
          onSignOut: () {},
          backendService: fakeAdmin,
          serverNodesProber: () => BackendDiscovery.probeAllNodes(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('admin_firebase_sync_pill')), findsOneWidget);
    expect(find.text('Firebase Sync: ON'), findsOneWidget);
    expect(find.byKey(const Key('admin_corpus_drift_badge')), findsOneWidget);
    expect(find.text('CORPUS DRIFT'), findsOneWidget);
    expect(find.textContaining('v:aaa111222333'), findsOneWidget);
    expect(find.textContaining('v:bbb444555666'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('offline server stays disabled until it sends a newer fresh active poll', () async {
    BackendDiscovery.resetForTest(adminCanSwitch: true);
    final deadUrl = 'https://dead-node.example.ts.net';
    final tOld = DateTime.now().toUtc().subtract(const Duration(seconds: 20));
    BackendDiscovery.recordServerActivenessPoll(
      BackendActivenessPoll(
        url: deadUrl,
        nodeId: 'dead-node',
        active: true,
        status: 'ok',
        lastPollAt: tOld,
        rawLastPollAt: tOld.toIso8601String(),
      ),
    );

    var probeCalls = 0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      probeCalls++;
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: false,
        checkedAt: DateTime(2026, 12, 29),
      );
    };

    final status = await BackendDiscovery.probeNode(deadUrl);
    expect(status.healthy, isFalse);
    expect(BackendDiscovery.isDisabled(deadUrl), isTrue);
    expect(BackendDiscovery.isCoolingDown(deadUrl), isTrue);

    // Even if server starts answering HTTP again, discovery MUST NOT touch or re-enable it yet.
    probeCalls = 0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      probeCalls++;
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: true,
        latencyMs: 55,
        checkedAt: DateTime(2026, 12, 29),
      );
    };
    final skipped = await BackendDiscovery.probeNode(deadUrl);
    expect(skipped.disabled, isTrue);
    expect(skipped.awaitingPoll, isTrue);
    expect(probeCalls, 0);

    // Replaying the SAME old poll timestamp MUST NOT re-enable the node.
    expect(
      BackendDiscovery.recordServerActivenessPoll(
        BackendActivenessPoll(
          url: deadUrl,
          nodeId: 'dead-node',
          active: true,
          status: 'ok',
          lastPollAt: tOld,
          rawLastPollAt: tOld.toIso8601String(),
        ),
      ),
      isFalse,
    );
    expect(BackendDiscovery.isDisabled(deadUrl), isTrue);

    // A brand-new fresh active poll from the server re-enables it immediately!
    final tNew = DateTime.now().toUtc();
    expect(
      BackendDiscovery.recordServerActivenessPoll(
        BackendActivenessPoll(
          url: deadUrl,
          nodeId: 'dead-node',
          active: true,
          status: 'ok',
          lastPollAt: tNew,
          rawLastPollAt: tNew.toIso8601String(),
        ),
      ),
      isTrue,
    );
    expect(BackendDiscovery.isDisabled(deadUrl), isFalse);
    final recovered = await BackendDiscovery.probeNode(deadUrl);
    expect(recovered.healthy, isTrue);
    expect(probeCalls, 1);

    // Server sending active: false disables immediately without waiting for a failed request.
    final tOff = tNew.add(const Duration(seconds: 2));
    BackendDiscovery.recordServerActivenessPoll(
      BackendActivenessPoll(
        url: deadUrl,
        nodeId: 'dead-node',
        active: false,
        status: 'offline',
        lastPollAt: tOff,
        rawLastPollAt: tOff.toIso8601String(),
      ),
    );
    expect(BackendDiscovery.isDisabled(deadUrl), isTrue);

    // Manual pin pointing to offline node rejects immediately and fails over to healthy node.
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final alive = url.contains('desktop-3ep8fpk');
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: alive,
        latencyMs: alive ? 95 : null,
        checkedAt: DateTime(2026, 12, 29),
      );
    };
    await BackendDiscovery.setManualServer('https://homelab.taild48847.ts.net');
    final fallback = await BackendDiscovery.discover(scanLocalNetwork: false);
    expect(fallback, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(BackendDiscovery.isDisabled('https://homelab.taild48847.ts.net'), isTrue);
  });

  test('non-admin accounts are ALWAYS forced into auto mode and bestImmediateUrl picks lowest latency', () async {
    // Admin pins homelab manually.
    BackendDiscovery.resetForTest(adminCanSwitch: true);
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final isDesktop = url.contains('desktop-3ep8fpk');
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: isDesktop,
        latencyMs: isDesktop ? 120 : null,
        checkedAt: DateTime(2026, 12, 29),
      );
    };
    await BackendDiscovery.setManualServer('https://homelab.taild48847.ts.net');
    expect(BackendDiscovery.isAutoMode, isFalse);

    // Normal user logs in -> ALWAYS auto, ignores dead manual pin, picks live desktop immediately.
    final resolved = await BackendDiscovery.setRolePolicy(isAdmin: false, reprobe: true);
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(resolved, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(BackendDiscovery.bestImmediateUrl(), 'https://desktop-3ep8fpk.taila38ac5.ts.net');

    // Manual switch attempts by non-admin are ignored and stay auto on live server.
    final blocked = await BackendDiscovery.setManualServer('https://homelab.taild48847.ts.net');
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(blocked, 'https://desktop-3ep8fpk.taila38ac5.ts.net');

    // When both servers are marked failed, re-enabling desktop via a newer active poll puts it back immediately.
    BackendDiscovery.markFailed('https://homelab.taild48847.ts.net');
    BackendDiscovery.markFailed('https://desktop-3ep8fpk.taila38ac5.ts.net');
    final now = DateTime.now().toUtc();
    BackendDiscovery.recordServerActivenessPoll(
      BackendActivenessPoll(
        url: 'https://desktop-3ep8fpk.taila38ac5.ts.net',
        nodeId: 'desktop-3ep8fpk',
        active: true,
        status: 'ok',
        lastPollAt: now,
        rawLastPollAt: now.toIso8601String(),
      ),
    );
    expect(BackendDiscovery.bestImmediateUrl(), 'https://desktop-3ep8fpk.taila38ac5.ts.net');
  });
}
