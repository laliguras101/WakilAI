import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/admin_backend_service.dart';
import 'package:wakil_ai/services/backend_discovery.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/view/dashboard/admin_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pcUrl = 'https://desktop-3ep8fpk.taila38ac5.ts.net';
  const homelabUrl = 'https://homelab-1.taild48847.ts.net';

  setUp(() {
    BackendDiscovery.resetForTest();
    BackendDiscovery.jitterFactorOverride = 0.0;
  });

  test('equal-priority seed pool uses homelab-1 and desktop-3ep8fpk and validates https registry', () {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>[
        'https://teammate-a.tailnet.ts.net/',
        'http://insecure-public.example.com',
      ],
    );
    expect(BackendDiscovery.nodeLabel(homelabUrl), 'Homelab');
    expect(BackendDiscovery.nodeLabel('https://homelab.taild48847.ts.net'), 'Homelab');
    expect(BackendDiscovery.nodeLabel(pcUrl), 'Desktop PC');
    final list = BackendDiscovery.candidates();
    expect(list, contains(homelabUrl));
    expect(list, isNot(contains('https://homelab.taild48847.ts.net')));
    expect(list, contains(pcUrl));
    expect(list, contains('https://teammate-a.tailnet.ts.net'));
    expect(list, isNot(contains('http://insecure-public.example.com')));
  });

  test('failoverFrom opens circuit on failed node and falls back to fastest PC then teammate node', () async {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>['https://teammate-a.tailnet.ts.net'],
    );
    BackendDiscovery.jitterFactorOverride = 0.0;
    final latencies = <String, int?>{
      pcUrl: 95,
      'https://teammate-a.tailnet.ts.net': 180,
    };
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final ms = latencies[url];
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: ms != null,
        latencyMs: ms,
        checkedAt: DateTime(2026, 12, 30),
      );
    };

    final second = await BackendDiscovery.failoverFrom(
      homelabUrl,
      scanLocalNetwork: false,
    );
    expect(second, pcUrl);
    expect(PromptBackendService.defaultBackendBaseUrl(), pcUrl);
    expect(BackendDiscovery.isCoolingDown(homelabUrl), isTrue);
    expect(BackendDiscovery.circuitStateFor(homelabUrl), BackendCircuitState.open);

    final third = await BackendDiscovery.failoverFrom(
      second!,
      exclude: const <String>{homelabUrl},
      scanLocalNetwork: false,
    );
    expect(third, 'https://teammate-a.tailnet.ts.net');
    expect(PromptBackendService.defaultBackendBaseUrl(), 'https://teammate-a.tailnet.ts.net');
  });

  test('isFailoverWorthyError detects 429/502/503/504 and network errors (429 never trips circuit)', () {
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 502 Bad Gateway')), isTrue);
    expect(BackendDiscovery.shouldTripCircuit(const HttpException('HTTP 502 Bad Gateway')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 503 Unavailable')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 429 Quota')), isTrue);
    expect(BackendDiscovery.shouldTripCircuit(const HttpException('HTTP 429 Quota')), isFalse);
    expect(BackendDiscovery.isFailoverWorthyError(const SocketException('refused')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 400 Invalid request')), isFalse);
  });

  test('auto mode selects fastest healthy server by latency and manual mode pins chosen server', () async {
    BackendDiscovery.resetForTest(
      adminCanSwitch: true,
      registryUrls: const <String>['https://teammate-fast.tailnet.ts.net'],
    );
    BackendDiscovery.jitterFactorOverride = 0.0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final map = <String, int?>{
        homelabUrl: 820,
        pcUrl: 140,
        'https://teammate-fast.tailnet.ts.net': 65,
      };
      final ms = map[url];
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: ms != null,
        latencyMs: ms,
        qdrantPoints: 53775,
        checkedAt: DateTime(2026, 12, 30),
      );
    };

    final probed = await BackendDiscovery.probeAllNodes();
    expect(probed.first.url, 'https://teammate-fast.tailnet.ts.net');
    expect(probed.first.latencyMs, 65);
    expect(probed[1].url, pcUrl);
    expect(probed[2].url, homelabUrl);

    final best = await BackendDiscovery.setAutoMode();
    expect(best, 'https://teammate-fast.tailnet.ts.net');
    expect(BackendDiscovery.isAutoMode, isTrue);

    await BackendDiscovery.setManualServer(pcUrl);
    expect(BackendDiscovery.isAutoMode, isFalse);
    expect(BackendDiscovery.active, pcUrl);

    final resolved = await BackendDiscovery.discover(scanLocalNetwork: false);
    expect(resolved, pcUrl);
  });

  test('circuit breaker recovers via exponential backoff halfOpen probe and fresh Firestore poll without deadlock', () async {
    var fakeNow = DateTime.utc(2026, 12, 30, 3, 0, 0);
    BackendDiscovery.resetForTest(adminCanSwitch: true);
    BackendDiscovery.clockOverride = () => fakeNow;
    BackendDiscovery.jitterFactorOverride = 0.0;

    final nodeUrl = 'https://flaky-node.example.ts.net';
    var probeCalls = 0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      probeCalls++;
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: false,
        checkedAt: fakeNow,
      );
    };

    // 1st failure -> open for 10s
    await BackendDiscovery.probeNode(nodeUrl);
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.open);

    // Still inside 10s window -> skipped (no thundering herd)
    fakeNow = fakeNow.add(const Duration(seconds: 5));
    probeCalls = 0;
    final skipped = await BackendDiscovery.probeNode(nodeUrl);
    expect(skipped.circuitState, BackendCircuitState.open);
    expect(skipped.retryInSeconds(now: fakeNow), 5);
    expect(probeCalls, 0);

    // After 10s -> halfOpen canary allowed! Failing again doubles backoff to 20s.
    fakeNow = fakeNow.add(const Duration(seconds: 5));
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.halfOpen);
    await BackendDiscovery.probeNode(nodeUrl);
    expect(probeCalls, 1);
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.open);
    final openStatus = await BackendDiscovery.probeNode(nodeUrl);
    expect(openStatus.retryInSeconds(now: fakeNow), 20);

    // A strictly newer fresh active Firestore poll transitions open -> halfOpen immediately!
    final newerPoll = fakeNow.add(const Duration(seconds: 2));
    fakeNow = newerPoll;
    expect(
      BackendDiscovery.recordServerActivenessPoll(
        BackendActivenessPoll(
          url: nodeUrl,
          nodeId: 'flaky',
          active: true,
          status: 'ok',
          lastPollAt: newerPoll,
          rawLastPollAt: newerPoll.toIso8601String(),
        ),
      ),
      isTrue,
    );
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.halfOpen);

    // Canary probe succeeds -> circuit closes and backoff resets.
    BackendDiscovery.nodeProbeOverride = (url, _) async => BackendNodeStatus(
          url: url,
          label: BackendDiscovery.nodeLabel(url),
          healthy: true,
          latencyMs: 90,
          checkedAt: fakeNow,
        );
    final recovered = await BackendDiscovery.probeNode(nodeUrl);
    expect(recovered.healthy, isTrue);
    expect(recovered.circuitState, BackendCircuitState.closed);

    // Explicit shutdown poll opens immediately (30s cooldown).
    final offPoll = fakeNow.add(const Duration(seconds: 1));
    fakeNow = offPoll;
    BackendDiscovery.recordServerActivenessPoll(
      BackendActivenessPoll(
        url: nodeUrl,
        nodeId: 'flaky',
        active: false,
        status: 'offline',
        lastPollAt: offPoll,
        rawLastPollAt: offPoll.toIso8601String(),
      ),
    );
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.open);
    final shutdownStatus = await BackendDiscovery.probeNode(nodeUrl);
    expect(shutdownStatus.explicitOfflinePoll, isTrue);
    expect(shutdownStatus.retryInSeconds(now: fakeNow), 30);

    // Replaying the SAME stale poll timestamp does NOT re-enable.
    expect(
      BackendDiscovery.recordServerActivenessPoll(
        BackendActivenessPoll(
          url: nodeUrl,
          nodeId: 'flaky',
          active: true,
          status: 'ok',
          lastPollAt: newerPoll,
          rawLastPollAt: newerPoll.toIso8601String(),
        ),
      ),
      isFalse,
    );
    expect(BackendDiscovery.circuitStateFor(nodeUrl), BackendCircuitState.open);
  });

  test('EWMA latency smoothing and hysteresis prevent route flapping', () async {
    expect(BackendDiscovery.shouldSwitchByLatency(currentMs: 120, candidateMs: 105), isFalse);
    expect(BackendDiscovery.shouldSwitchByLatency(currentMs: 120, candidateMs: 70), isTrue);
    expect(BackendDiscovery.shouldSwitchByLatency(currentMs: 500, candidateMs: 420), isFalse);
    expect(BackendDiscovery.shouldSwitchByLatency(currentMs: 500, candidateMs: 350), isTrue);

    BackendDiscovery.resetForTest();
    BackendDiscovery.jitterFactorOverride = 0.0;
    var pcMs = 100;
    var hlMs = 130;
    BackendDiscovery.nodeProbeOverride = (url, _) async => BackendNodeStatus(
          url: url,
          label: BackendDiscovery.nodeLabel(url),
          healthy: true,
          latencyMs: url == pcUrl ? pcMs : hlMs,
          checkedAt: DateTime(2026, 12, 30),
        );

    expect(await BackendDiscovery.discover(scanLocalNetwork: false), pcUrl);
    // Small spike flips raw latency (pc=115 vs hl=108), but hysteresis keeps pcUrl stable.
    pcMs = 115;
    hlMs = 108;
    expect(await BackendDiscovery.refresh(scanLocalNetwork: false), pcUrl);
    // Sustained large win shifts EWMA over threshold and switches cleanly to homelab-1.
    pcMs = 500;
    hlMs = 80;
    String? winner;
    for (var i = 0; i < 4; i++) {
      winner = await BackendDiscovery.refresh(scanLocalNetwork: false);
    }
    expect(winner, homelabUrl);
  });

  testWidgets('AdminWorkspaceScreen shows circuit retry badge, switches manually and returns to auto (360dp)', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    BackendDiscovery.resetForTest(
      adminCanSwitch: true,
      registryUrls: const <String>['https://teammate-a.tailnet.ts.net'],
    );
    BackendDiscovery.jitterFactorOverride = 0.0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final latencies = <String, int?>{
        homelabUrl: 900,
        pcUrl: 120,
        'https://teammate-a.tailnet.ts.net': null,
      };
      final ms = latencies[url];
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: ms != null,
        latencyMs: ms,
        qdrantPoints: ms != null ? 53775 : null,
        checkedAt: DateTime(2026, 12, 30),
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
        checkedAt: DateTime(2026, 12, 30),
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
    expect(find.textContaining('Retry'), findsWidgets);
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(BackendDiscovery.active, pcUrl);

    await tester.tap(find.byKey(const Key('admin_server_node_$homelabUrl')));
    await tester.pumpAndSettle();
    expect(BackendDiscovery.isAutoMode, isFalse);
    expect(BackendDiscovery.active, homelabUrl);
    expect(find.text('MANUAL'), findsOneWidget);

    await tester.tap(find.byKey(const Key('admin_server_auto_mode_button')));
    await tester.pumpAndSettle();
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(BackendDiscovery.active, pcUrl);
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
        checkedAt: DateTime(2026, 12, 30),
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
          checkedAt: DateTime(2026, 12, 30),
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

  test('non-admin accounts are ALWAYS forced into auto mode and bestImmediateUrl never dead-ends', () async {
    var t = DateTime.utc(2026, 12, 30, 3, 0, 0);
    BackendDiscovery.resetForTest(adminCanSwitch: true);
    BackendDiscovery.clockOverride = () => t;
    BackendDiscovery.jitterFactorOverride = 0.0;
    BackendDiscovery.nodeProbeOverride = (url, _) async {
      final isDesktop = url == pcUrl;
      return BackendNodeStatus(
        url: url,
        label: BackendDiscovery.nodeLabel(url),
        healthy: isDesktop,
        latencyMs: isDesktop ? 120 : null,
        checkedAt: DateTime(2026, 12, 30),
      );
    };
    await BackendDiscovery.setManualServer(homelabUrl);
    expect(BackendDiscovery.isAutoMode, isFalse);

    final resolved = await BackendDiscovery.setRolePolicy(isAdmin: false, reprobe: true);
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(resolved, pcUrl);
    expect(BackendDiscovery.bestImmediateUrl(), pcUrl);

    final blocked = await BackendDiscovery.setManualServer(homelabUrl);
    expect(BackendDiscovery.isAutoMode, isTrue);
    expect(blocked, pcUrl);

    // When both servers are open, bestImmediateUrl still picks the one expiring soonest.
    // homelabUrl already failed once during setRolePolicy (2nd failure -> 20s backoff),
    // while pcUrl fails for the 1st time (10s backoff), so pcUrl expires sooner.
    BackendDiscovery.markFailed(homelabUrl); // openCount=2 -> expires t+20s
    t = t.add(const Duration(seconds: 4));
    BackendDiscovery.markFailed(pcUrl); // openCount=1 -> expires t+14s
    expect(BackendDiscovery.bestImmediateUrl(), pcUrl);

    // Wait past homelabUrl's backoff only if it were sooner; mark homelabUrl halfOpen via newer poll.
    BackendDiscovery.recordServerActivenessPoll(
      BackendActivenessPoll(
        url: homelabUrl,
        nodeId: 'homelab-1',
        active: true,
        status: 'ok',
        lastPollAt: t,
        rawLastPollAt: t.toIso8601String(),
      ),
    );
    expect(BackendDiscovery.bestImmediateUrl(), homelabUrl);
  });
}
