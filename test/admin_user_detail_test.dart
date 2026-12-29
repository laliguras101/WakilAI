import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/admin_backend_service.dart';
import 'package:wakil_ai/view/dashboard/admin_user_detail_screen.dart';

AdminUserDetail _buildRichDetail({bool isAdmin = false}) {
  final profile = AdminObservedUser(
    uid: 'uid-citizen-9001',
    email: 'citizen.long.email.address@example.com.np',
    displayName: 'Hari Prasad Sharma Bhattarai',
    emailVerified: true,
    accountStatus: isAdmin ? 'ADMIN' : 'ACTIVE',
    isAdmin: isAdmin,
    suspended: false,
    requestCount: 42,
    chatCount: 5,
    totalTokens: 18450,
    estCostUsd: 0.1425,
    lastPlatform: 'android',
    lastAppVersion: '2.4.0',
    lastLanguage: 'EN',
    feedbackUp: 6,
    feedbackDown: 1,
    feedbackFlags: 1,
    providers: const <String>['google.com', 'password'],
    note: 'VIP beta tester for Nepal property law queries.',
    lastSeenAt: '2026-12-28T10:15:00Z',
  );

  return AdminUserDetail(
    uid: profile.uid,
    profile: profile,
    authRecord: AdminUserAuthRecord(
      uid: profile.uid,
      email: profile.email,
      displayName: profile.displayName,
      emailVerified: true,
      disabled: false,
      phoneNumber: '+9779812345678',
      photoUrl: 'https://example.com/avatars/hari-very-long-url-segment.png',
      providers: const <String>['google.com', 'password'],
      customClaims: <String, dynamic>{
        'role': isAdmin ? 'admin' : 'citizen',
        'tier': 'advocate_plus',
        'api_key': '[REDACTED]',
      },
      creationMs: 1700000000000,
      lastSignInMs: 1735000000000,
      lastRefreshMs: 1735003600000,
      tokensValidAfterMs: 1734990000000,
    ),
    usage: const AdminUserUsageSummary(
      totalRequests: 42,
      totalChats: 5,
      totalTokens: 18450,
      totalEstCostUsd: 0.1425,
      errorCount: 2,
      avgLatencyMs: 640,
      p95LatencyMs: 1820,
      sttTotal: 9,
      sttGeminiHits: 7,
      sttFallbackHits: 2,
      modelBreakdown: <String, int>{
        'gemini-2.5-flash': 31,
        'gemini-2.5-pro': 11,
      },
      languageBreakdown: <String, int>{
        'EN': 28,
        'NP': 14,
      },
      platformBreakdown: <String, int>{
        'android': 36,
        'web': 6,
      },
      appVersionBreakdown: <String, int>{
        '2.4.0': 38,
        '2.3.9': 4,
      },
      errorCodeBreakdown: <String, int>{
        'HTTP_500': 1,
        'TIMEOUT': 1,
      },
    ),
    apiEvents: const <AdminUserApiEvent>[
      AdminUserApiEvent(
        id: 101,
        tsIso: '2026-12-28T10:14:22Z',
        method: 'POST',
        path: '/api/v1/chat/stream/with/a/very/long/path/segment',
        statusCode: 200,
        latencyMs: 620,
        appVersion: '2.4.0',
        platform: 'android',
        language: 'EN',
        modelUsed: 'gemini-2.5-flash',
        promptTokens: 310,
        completionTokens: 480,
        totalTokens: 790,
        estCostUsd: 0.0042,
        usedRag: true,
        usedNkp: true,
        usedWeb: false,
      ),
      AdminUserApiEvent(
        id: 102,
        tsIso: '2026-12-28T09:50:11Z',
        method: 'POST',
        path: '/api/v1/chat',
        statusCode: 500,
        latencyMs: 1820,
        appVersion: '2.4.0',
        platform: 'android',
        language: 'NP',
        modelUsed: 'gemini-2.5-pro',
        totalTokens: 0,
        estCostUsd: 0.0,
        usedWeb: true,
        errorCode: 'HTTP_500',
        detail: 'Upstream model timeout during precedent synthesis.',
      ),
    ],
    sttEvents: const <AdminUserSttEvent>[
      AdminUserSttEvent(
        id: 201,
        tsIso: '2026-12-28T09:48:00Z',
        modelUsed: 'gemini-2.5-flash',
        mode: 'dictate',
        locale: 'ne-NP',
        latencyMs: 310,
        usedFallback: false,
        ok: true,
      ),
      AdminUserSttEvent(
        id: 202,
        tsIso: '2026-12-28T09:45:00Z',
        modelUsed: 'device-stt',
        mode: 'dictate',
        locale: 'en-US',
        latencyMs: 190,
        usedFallback: true,
        ok: false,
      ),
    ],
    feedback: const <AdminFeedbackItem>[
      AdminFeedbackItem(
        id: 301,
        tsIso: '2026-12-28T10:00:00Z',
        userUid: 'uid-citizen-9001',
        userEmail: 'citizen.long.email.address@example.com.np',
        chatId: 'chat_1',
        messageId: 'msg_2',
        rating: 'flag',
        reason: 'Citation mismatch',
        modelUsed: 'gemini-2.5-pro',
        queryExcerpt: 'My landlord kept my NPR 50,000 security deposit.',
        responseExcerpt: 'Check Muluki Civil Code 2074 section 390.',
        citations: <String>['Muluki Civil Code 2074 s.390'],
        resolved: false,
      ),
    ],
    userMemory: const <AdminUserMemoryItem>[
      AdminUserMemoryItem(
        id: 'mem_u_1',
        bucket: 'user',
        content: 'Advocate practicing property and tenancy law in Lalitpur.',
        pinned: true,
        source: 'manual',
        kind: 'durable',
        priorityPct: 92,
        eventDate: '2026-11-01',
        isPast: true,
        accessCount: 14,
        displayDate: 'Nov 1, 2026',
        createdAt: '2026-11-01T08:00:00Z',
        updatedAt: '2026-12-20T08:00:00Z',
      ),
    ],
    savedMemory: const <AdminUserMemoryItem>[
      AdminUserMemoryItem(
        id: 'mem_s_1',
        bucket: 'memory',
        content: 'Upcoming mediation hearing at Patan High Court.',
        pinned: false,
        source: 'auto',
        kind: 'episodic',
        priorityPct: 85,
        eventDate: '2027-01-15',
        isPast: false,
        accessCount: 4,
        displayDate: 'Jan 15, 2027',
        createdAt: '2026-12-22T09:00:00Z',
        updatedAt: '2026-12-28T09:00:00Z',
      ),
    ],
    memoryPrefs: const <String, dynamic>{
      'memory_paused': false,
      'preferred_script': 'auto',
      'response_style': 'balanced',
    },
    memoryRecentTurns: const <AdminUserMemoryTurn>[
      AdminUserMemoryTurn(
        chatId: 'chat_1',
        role: 'user',
        content: 'Can I issue a 15-day deposit refund demand notice?',
        createdAt: '2026-12-28T10:12:00Z',
        priorityPct: 74,
        eventDate: '2027-02-10',
      ),
    ],
    cases: const <AdminUserCaseItem>[
      AdminUserCaseItem(
        id: 'case_1',
        caseNo: '082-CI-101',
        title: 'Hari vs Landlord Enterprises',
        court: 'Lalitpur District Court',
        parties: 'Hari Sharma vs Landlord Enterprises',
        caseType: 'Civil',
        nextDate: '2027-01-15',
        dateKind: 'peshi',
        status: 'active',
        notes: 'Bring signed lease agreement and bank receipts.',
        events: <Map<String, dynamic>>[
          <String, dynamic>{
            'event_date': '2026-12-10',
            'outcome': 'Adjourned for mediation',
            'new_next_date': '2027-01-15',
          },
        ],
      ),
    ],
    chats: const <AdminUserChatThread>[
      AdminUserChatThread(
        id: 'chat_1',
        title: 'Tenant Security Deposit Dispute in Lalitpur District',
        lastMessage: 'Notice period under the lease is 35 days.',
        pinned: true,
        language: 'EN',
        createdAt: '2026-12-20T10:00:00Z',
        updatedAt: '2026-12-28T10:14:22Z',
        messageCount: 120,
        messages: <AdminUserMessageItem>[
          AdminUserMessageItem(
            id: 'msg_1',
            sender: 'USER',
            content: 'My landlord kept my security deposit in Lalitpur.',
            createdAt: '2026-12-28T10:12:00Z',
            rawMeta: <String, dynamic>{
              'clientDevice': 'android',
              'api_key': '[REDACTED]',
            },
          ),
          AdminUserMessageItem(
            id: 'msg_2',
            sender: 'ASSISTANT',
            content: 'Under Muluki Civil Code 2074, review the lease terms.',
            createdAt: '2026-12-28T10:14:22Z',
            citations: <String>['Muluki Civil Code 2074 s.390'],
            citationDetails: <Map<String, dynamic>>[
              <String, dynamic>{
                'label': 's.390',
                'text': 'House rent agreement terms',
              },
            ],
            nkpPrecedents: <Map<String, dynamic>>[
              <String, dynamic>{
                'nirnaya_no': '10452',
                'title': 'Lease Deposit Precedent',
              },
            ],
            toolSteps: <String>['search_nepal_law', 'lookup_nkp'],
            takeaways: <Map<String, dynamic>>[
              <String, dynamic>{'num': 1, 'text': 'Keep written receipts'},
            ],
            thinking: 'Checked Muluki Civil Code chapter on house rent.',
            usedRag: true,
            usedNkp: true,
            hasCanvasDoc: true,
            canvasDocId: 'doc_1',
            feedback: 'down',
            flagged: true,
            rawMeta: <String, dynamic>{
              'traceId': 'trace-xyz-9988',
              'statuteRef': 'refs/statutes/muluki_civil_402',
              'rawBlob': '<bytes:6>',
            },
          ),
        ],
      ),
    ],
    canvasDocs: const <AdminUserCanvasDoc>[
      AdminUserCanvasDoc(
        id: 'doc_1',
        title: 'Formal Security Deposit Demand Notice Draft',
        docType: 'notice',
        language: 'EN',
        wordCount: 420,
        summary: 'Formal notice demanding refund of NPR 50,000.',
        citations: <String>['Muluki Civil Code 2074 s.390'],
        chatId: 'chat_1',
        updatedAt: '2026-12-28T10:14:22Z',
        contentMarkdown:
            '# Demand Notice\nPlease refund NPR 50,000 within 15 days of receipt.',
      ),
    ],
    firestoreConnected: true,
  );
}

Future<void> _setPhoneViewport(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _scrollThroughActiveTab(WidgetTester tester) async {
  final innerScrollables = find.descendant(
    of: find.byType(TabBarView),
    matching: find.byType(Scrollable),
  );
  if (innerScrollables.evaluate().isEmpty) return;
  for (var i = 0; i < 6; i++) {
    await tester.drag(innerScrollables.first, const Offset(0, -450));
    await tester.pumpAndSettle();
  }
}

Future<void> _scrollToFind(WidgetTester tester, Finder finder) async {
  final innerScrollables = find.descendant(
    of: find.byType(TabBarView),
    matching: find.byType(Scrollable),
  );
  for (var i = 0; i < 10 && finder.evaluate().isEmpty; i++) {
    if (innerScrollables.evaluate().isEmpty) break;
    await tester.drag(innerScrollables.first, const Offset(0, -320));
    await tester.pumpAndSettle();
  }
  expect(finder, findsWidgets);
}

void main() {
  test('AdminUserDetail.fromJson parses full backend payload safely', () {
    final detail = AdminUserDetail.fromJson(const <String, dynamic>{
      'uid': 'uid-1',
      'firestore_connected': true,
      'profile': <String, dynamic>{
        'uid': 'uid-1',
        'email': 'u@example.com',
        'display_name': 'User One',
        'email_verified': true,
        'account_status': 'ACTIVE',
      },
      'auth_record': <String, dynamic>{
        'uid': 'uid-1',
        'email': 'u@example.com',
        'providers': <String>['google.com'],
        'custom_claims': <String, dynamic>{'role': 'citizen'},
        'creation_ms': 1700000000000,
      },
      'usage': <String, dynamic>{
        'total_requests': 12,
        'total_chats': 3,
        'total_tokens': 5000,
        'total_est_cost_usd': 0.05,
        'error_count': 1,
        'avg_latency_ms': 400,
        'p95_latency_ms': 900,
        'stt_total': 4,
        'stt_gemini_hits': 3,
        'stt_fallback_hits': 1,
        'model_breakdown': <String, int>{'gemini-2.5-flash': 12},
        'language_breakdown': <String, int>{'EN': 10, 'NP': 2},
        'platform_breakdown': <String, int>{'android': 12},
        'app_version_breakdown': <String, int>{'2.4.0': 12},
        'error_code_breakdown': <String, int>{'HTTP_500': 1},
      },
      'api_events': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 1,
          'method': 'POST',
          'path': '/api/v1/chat',
          'status_code': 200,
          'used_rag': true,
        },
      ],
      'stt_events': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 2,
          'model_used': 'gemini-2.5-flash',
          'used_fallback': false,
          'ok': true,
        },
      ],
      'feedback': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 3,
          'user_uid': 'uid-1',
          'user_email': 'u@example.com',
          'rating': 'flag',
          'reason': 'Wrong date',
          'citations': <String>['s.12'],
          'resolved': false,
        },
      ],
      'memory': <String, dynamic>{
        'prefs': <String, dynamic>{'memory_paused': false},
        'user_entries': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'u1',
            'bucket': 'user',
            'content': 'Lives in Kathmandu',
            'priority_pct': 88,
            'event_date': '2026-10-01',
            'is_past': true,
          },
        ],
        'memory_entries': <Map<String, dynamic>>[],
        'recent_turns': <Map<String, dynamic>>[
          <String, dynamic>{
            'chat_id': 'c1',
            'role': 'user',
            'content': 'Sample turn',
            'priority_pct': 70,
            'event_date': '2027-01-20',
          },
        ],
      },
      'cases': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'case1',
          'case_no': '082-CI-1',
          'title': 'Sample Case',
          'status': 'closed',
          'events': <Map<String, dynamic>>[
            <String, dynamic>{'outcome': 'Settled'},
          ],
        },
      ],
      'chats': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'c1',
          'title': 'Chat One',
          'message_count': 25,
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'm1',
              'sender': 'ASSISTANT',
              'content': 'Hello',
              'raw_meta': <String, dynamic>{'traceId': 't1'},
            },
          ],
        },
      ],
      'canvas_docs': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'd1',
          'title': 'Notice',
          'wordCount': 120,
          'contentMarkdown': '# Notice',
        },
      ],
    });

    expect(detail.firestoreConnected, isTrue);
    expect(detail.usage.sttTotal, 4);
    expect(detail.usage.sttGeminiHits, 3);
    expect(detail.usage.sttFallbackHits, 1);
    expect(detail.userMemory.single.priorityPct, 88);
    expect(detail.userMemory.single.isPast, isTrue);
    expect(detail.memoryRecentTurns.single.eventDate, '2027-01-20');
    expect(detail.chats.single.messageCount, 25);
    expect(detail.chats.single.messages.single.rawMeta['traceId'], 't1');
    expect(detail.canvasDocs.single.wordCount, 120);
  });

  testWidgets(
    'AdminUserDetailScreen renders all 4 tabs at 360x800dp with zero overflow',
    (WidgetTester tester) async {
      await _setPhoneViewport(tester);
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        oldOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = oldOnError);

      final detail = _buildRichDetail();
      final service = AdminBackendService(
        userDetailFetcher: (_) async => detail,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AdminUserDetailScreen(
            initialUser: detail.profile,
            backendService: service,
            adminEmail: 'bhugol.gautam1@gmail.com',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shell & header assertions
      expect(find.byKey(const Key('admin_user_detail_screen')), findsOneWidget);
      expect(find.text('Hari Prasad Sharma Bhattarai'), findsWidgets);
      expect(find.byKey(const Key('admin_user_copy_uid_pill')), findsOneWidget);
      expect(find.byKey(const Key('admin_user_suspend_button')), findsOneWidget);

      // Tab 1: Overview
      expect(find.byKey(const Key('admin_user_tab_overview')), findsOneWidget);
      expect(find.text('42'), findsWidgets);
      await _scrollToFind(tester, find.text('Custom Claims JSON'));
      await _scrollToFind(tester, find.text('Telemetry Breakdowns'));
      await _scrollToFind(tester, find.textContaining('gemini-2.5-flash'));
      await _scrollToFind(tester, find.textContaining('HTTP_500'));
      await _scrollThroughActiveTab(tester);
      expect(tester.takeException(), isNull);

      // Tab 2: Chats & Meta (expand chat + message metadata + raw JSON)
      final chatsTab = find.byKey(const Key('admin_user_tab_chats'));
      await tester.ensureVisible(chatsTab);
      await tester.tap(chatsTab);
      await tester.pumpAndSettle();

      final chatCard = find.byKey(const Key('admin_chat_card_chat_1'));
      await _scrollToFind(tester, chatCard);
      await tester.ensureVisible(chatCard);
      await tester.tap(chatCard);
      await tester.pumpAndSettle();

      await _scrollToFind(
        tester,
        find.byKey(const Key('load_all_messages_chat_1')),
      );

      final metaToggle = find.byKey(const Key('msg_meta_toggle_msg_2'));
      await _scrollToFind(tester, metaToggle);
      await tester.ensureVisible(metaToggle);
      await tester.tap(metaToggle);
      await tester.pumpAndSettle();

      await _scrollToFind(
        tester,
        find.textContaining('Checked Muluki Civil Code chapter on house rent.'),
      );
      await _scrollToFind(tester, find.textContaining('trace-xyz-9988'));
      await _scrollThroughActiveTab(tester);
      expect(tester.takeException(), isNull);

      // Tab 3: Memory & Cases (priorityPct%, eventDate, PAST, recent turns, cases)
      final memoryTab = find.byKey(const Key('admin_user_tab_memory'));
      await tester.ensureVisible(memoryTab);
      await tester.tap(memoryTab);
      await tester.pumpAndSettle();

      await _scrollToFind(tester, find.text('92%'));
      expect(find.text('2026-11-01'), findsWidgets);
      expect(find.text('PAST'), findsWidgets);
      await _scrollToFind(tester, find.text('85%'));
      expect(find.text('2027-01-15'), findsWidgets);
      await _scrollToFind(tester, find.text('74%'));
      expect(find.text('2027-02-10'), findsWidgets);
      await _scrollToFind(
        tester,
        find.textContaining('Hari vs Landlord Enterprises'),
      );
      await _scrollToFind(
        tester,
        find.textContaining('Adjourned for mediation'),
      );
      await _scrollThroughActiveTab(tester);
      expect(tester.takeException(), isNull);

      // Tab 4: Canvas & Activity (canvas markdown preview, API events, STT, feedback)
      final activityTab = find.byKey(const Key('admin_user_tab_activity'));
      await tester.ensureVisible(activityTab);
      await tester.tap(activityTab);
      await tester.pumpAndSettle();

      final canvasToggle = find.byKey(const Key('canvas_preview_toggle_doc_1'));
      await _scrollToFind(tester, canvasToggle);
      await tester.ensureVisible(canvasToggle);
      await tester.tap(canvasToggle);
      await tester.pumpAndSettle();

      await _scrollToFind(
        tester,
        find.textContaining('Please refund NPR 50,000'),
      );
      await _scrollToFind(tester, find.text('API Events (2)'));
      await _scrollToFind(tester, find.textContaining('HTTP_500'));
      await _scrollToFind(tester, find.textContaining('device-stt'));
      await _scrollToFind(tester, find.textContaining('Citation mismatch'));
      await _scrollThroughActiveTab(tester);
      expect(tester.takeException(), isNull);

      expect(
        errors,
        isEmpty,
        reason: errors.map((e) => e.exceptionAsString()).join('\n'),
      );
    },
  );

  testWidgets(
    'AdminUserDetailScreen shows retry on error and protects admin accounts',
    (WidgetTester tester) async {
      await _setPhoneViewport(tester);
      var attempts = 0;
      final adminDetail = _buildRichDetail(isAdmin: true);
      final service = AdminBackendService(
        userDetailFetcher: (_) async {
          attempts += 1;
          if (attempts == 1) {
            throw Exception('Network hiccup');
          }
          return adminDetail;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AdminUserDetailScreen(
            initialUser: adminDetail.profile,
            backendService: service,
            adminEmail: 'bhugol.gautam1@gmail.com',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('admin_user_retry_button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('admin_user_retry_button')));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Admin Protected'), findsOneWidget);
      expect(find.byKey(const Key('admin_user_suspend_button')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
