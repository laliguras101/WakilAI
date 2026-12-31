import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'wakil_http_client.dart';

int _readInt(Map<String, dynamic> json, String key, {int fallback = 0}) {
  final raw = json[key];
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? fallback;
}

int? _readNullableInt(Map<String, dynamic> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString());
}

double _readDouble(
  Map<String, dynamic> json,
  String key, {
  double fallback = 0.0,
}) {
  final raw = json[key];
  if (raw is double) return raw;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw?.toString() ?? '') ?? fallback;
}

bool _readBool(Map<String, dynamic> json, String key) {
  final raw = json[key];
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  final str = raw?.toString().trim().toLowerCase() ?? '';
  return str == 'true' || str == '1';
}

String _readString(
  Map<String, dynamic> json,
  String key, {
  String fallback = '',
}) {
  final raw = json[key];
  if (raw == null) return fallback;
  final str = raw.toString();
  return str.isEmpty ? fallback : str;
}

List<String> _readStringList(dynamic raw) {
  if (raw is! List) return const <String>[];
  return List<String>.unmodifiable(
    raw.map((e) {
      if (e is Map || e is List) {
        try {
          return jsonEncode(e);
        } catch (_) {
          return e.toString();
        }
      }
      return e?.toString() ?? '';
    }),
  );
}

Map<String, int> _readIntMap(dynamic raw) {
  if (raw is! Map) return const <String, int>{};
  final out = <String, int>{};
  raw.forEach((k, v) {
    final val = v is int
        ? v
        : v is num
            ? v.toInt()
            : int.tryParse(v?.toString() ?? '') ?? 0;
    out[k.toString()] = val;
  });
  return Map<String, int>.unmodifiable(out);
}

Map<String, dynamic> _readDynamicMap(dynamic raw) {
  if (raw is! Map) return const <String, dynamic>{};
  final out = <String, dynamic>{};
  raw.forEach((k, v) {
    out[k.toString()] = v;
  });
  return Map<String, dynamic>.unmodifiable(out);
}

List<Map<String, dynamic>> _readMapList(dynamic raw) {
  if (raw is! List) return const <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final item in raw) {
    if (item is Map) {
      out.add(_readDynamicMap(item));
    }
  }
  return List<Map<String, dynamic>>.unmodifiable(out);
}

List<Map<String, dynamic>> _readTakeawayList(dynamic raw) {
  if (raw is! List) return const <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final item in raw) {
    if (item is Map) {
      out.add(_readDynamicMap(item));
    } else if (item != null && item.toString().trim().isNotEmpty) {
      out.add(
        Map<String, dynamic>.unmodifiable(
          <String, dynamic>{'summary': item.toString().trim()},
        ),
      );
    }
  }
  return List<Map<String, dynamic>>.unmodifiable(out);
}

/// Live subsystem telemetry snapshot fetched from FastAPI `/health` or
/// `/api/v1/admin/telemetry` (`US-53`).
@immutable
class AdminTelemetrySnapshot {
  final String status;
  final bool qdrantConnected;
  final String qdrantMode;
  final String qdrantCollection;
  final int qdrantPoints;
  final int bm25Docs;
  final int corpusDocuments;
  final String nodeId;
  final String corpusVersion;
  final String embeddingProvider;
  final String embeddingModel;
  final int embeddingDim;
  final String llmDefaultProvider;
  final String llmDefaultModel;
  final int geminiKeyPoolSize;
  final bool searxngConfigured;
  final bool tavilyConfigured;
  final bool geminiConfigured;
  final bool kiloConfigured;
  final bool openaiConfigured;
  final int healthLatencyMs;
  final DateTime checkedAt;

  const AdminTelemetrySnapshot({
    required this.status,
    required this.qdrantConnected,
    required this.qdrantMode,
    required this.qdrantCollection,
    required this.qdrantPoints,
    required this.bm25Docs,
    required this.corpusDocuments,
    this.nodeId = '',
    this.corpusVersion = '',
    required this.embeddingProvider,
    required this.embeddingModel,
    required this.embeddingDim,
    required this.llmDefaultProvider,
    required this.llmDefaultModel,
    this.geminiKeyPoolSize = 0,
    this.searxngConfigured = false,
    required this.tavilyConfigured,
    required this.geminiConfigured,
    required this.kiloConfigured,
    required this.openaiConfigured,
    required this.healthLatencyMs,
    required this.checkedAt,
  });

  bool get isOperational => status.toLowerCase() == 'ok' && qdrantConnected;

  bool get isIndexSynced =>
      qdrantConnected && qdrantPoints > 0 && qdrantPoints == bm25Docs;

  int get activeProvidersCount {
    var count = 0;
    if (geminiConfigured) count += 1;
    if (kiloConfigured) count += 1;
    if (openaiConfigured) count += 1;
    return count;
  }

  factory AdminTelemetrySnapshot.fromJson(
    Map<String, dynamic> json, {
    required int healthLatencyMs,
    DateTime? checkedAt,
  }) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    bool readBool(String key) {
      final raw = json[key];
      if (raw is bool) return raw;
      return raw?.toString().toLowerCase() == 'true';
    }

    String readStr(String key, [String fallback = '']) {
      final raw = json[key]?.toString().trim() ?? '';
      return raw.isEmpty ? fallback : raw;
    }

    return AdminTelemetrySnapshot(
      status: readStr('status', 'degraded'),
      qdrantConnected: readBool('qdrant_connected'),
      qdrantMode: readStr('qdrant_mode', 'embedded'),
      qdrantCollection: readStr('qdrant_collection'),
      qdrantPoints: readInt('qdrant_points'),
      bm25Docs: readInt('bm25_docs'),
      corpusDocuments: readInt('corpus_documents'),
      nodeId: readStr('node_id'),
      corpusVersion: readStr('corpus_version'),
      embeddingProvider: readStr('embedding_provider', 'unknown'),
      embeddingModel: readStr('embedding_model', 'unknown'),
      embeddingDim: readInt('embedding_dim'),
      llmDefaultProvider: readStr('llm_default_provider', 'gemini'),
      llmDefaultModel: readStr('llm_default_model', 'unknown'),
      geminiKeyPoolSize: readInt('gemini_key_pool_size'),
      searxngConfigured: readBool('searxng_configured'),
      tavilyConfigured: readBool('tavily_configured'),
      geminiConfigured: readBool('gemini_configured'),
      kiloConfigured: readBool('kilo_configured'),
      openaiConfigured: readBool('openai_configured'),
      healthLatencyMs: json['health_latency_ms'] is num
          ? (json['health_latency_ms'] as num).toInt()
          : healthLatencyMs,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }
}

/// Real daily API request count returned by `/api/v1/admin/telemetry`.
@immutable
class AdminDayVolume {
  final String dateKey;
  final String shortDay;
  final String fullDay;
  final int count;
  final double ratio;

  const AdminDayVolume({
    required this.dateKey,
    required this.shortDay,
    required this.fullDay,
    required this.count,
    required this.ratio,
  });

  factory AdminDayVolume.fromJson(Map<String, dynamic> json) {
    return AdminDayVolume(
      dateKey: (json['date_key'] ?? '').toString(),
      shortDay: (json['short_day'] ?? '-').toString(),
      fullDay: (json['full_day'] ?? '').toString(),
      count: (json['count'] as num?)?.toInt() ?? 0,
      ratio: ((json['ratio'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
    );
  }
}

/// Real aggregated request, latency, error, and observed-user metrics.
@immutable
class AdminMetrics {
  final int totalUsers;
  final int allowlistedAdminCount;
  final int activeUsers24h;
  final int suspendedUsers;
  final int totalRequests;
  final int dailyRequests;
  final int dailyChats;
  final int weeklyRequests;
  final int avgLatencyMs;
  final int p50LatencyMs;
  final int p95LatencyMs;
  final int p99LatencyMs;
  final int errorCount;
  final int dailyErrorCount;
  final double errorRatePct;
  final int totalTokens;
  final int dailyTokens;
  final double totalEstCostUsd;
  final double dailyEstCostUsd;
  final double ragHitPct;
  final double nkpHitPct;
  final double webHitPct;
  final Map<String, int> modelBreakdown;
  final Map<String, int> languageBreakdown;
  final Map<String, int> platformBreakdown;
  final Map<String, int> appVersionBreakdown;
  final Map<String, int> errorCodeBreakdown;
  final Map<String, int> nodeBreakdown;
  final bool clusterSynced;
  final int feedbackUp;
  final int feedbackDown;
  final int feedbackFlagged;
  final int feedbackOpenReview;
  final int sttTotal;
  final int sttGeminiHits;
  final int sttFallbackHits;
  final String peakDay;
  final int uptimeSeconds;
  final List<AdminDayVolume> weeklyVolume;

  const AdminMetrics({
    this.totalUsers = 0,
    this.allowlistedAdminCount = 1,
    this.activeUsers24h = 0,
    this.suspendedUsers = 0,
    this.totalRequests = 0,
    this.dailyRequests = 0,
    this.dailyChats = 0,
    this.weeklyRequests = 0,
    this.avgLatencyMs = 0,
    this.p50LatencyMs = 0,
    this.p95LatencyMs = 0,
    this.p99LatencyMs = 0,
    this.errorCount = 0,
    this.dailyErrorCount = 0,
    this.errorRatePct = 0.0,
    this.totalTokens = 0,
    this.dailyTokens = 0,
    this.totalEstCostUsd = 0.0,
    this.dailyEstCostUsd = 0.0,
    this.ragHitPct = 0.0,
    this.nkpHitPct = 0.0,
    this.webHitPct = 0.0,
    this.modelBreakdown = const <String, int>{},
    this.languageBreakdown = const <String, int>{},
    this.platformBreakdown = const <String, int>{},
    this.appVersionBreakdown = const <String, int>{},
    this.errorCodeBreakdown = const <String, int>{},
    this.nodeBreakdown = const <String, int>{},
    this.clusterSynced = false,
    this.feedbackUp = 0,
    this.feedbackDown = 0,
    this.feedbackFlagged = 0,
    this.feedbackOpenReview = 0,
    this.sttTotal = 0,
    this.sttGeminiHits = 0,
    this.sttFallbackHits = 0,
    this.peakDay = 'No traffic yet',
    this.uptimeSeconds = 0,
    this.weeklyVolume = const <AdminDayVolume>[],
  });

  factory AdminMetrics.fromJson(Map<String, dynamic> json) {
    int readInt(String key) => (json[key] as num?)?.toInt() ?? 0;
    Map<String, int> readMap(String key) {
      final raw = json[key];
      if (raw is! Map) return const <String, int>{};
      return raw.map((k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0));
    }

    final toolMap = json['tool_hit_rates'] is Map
        ? json['tool_hit_rates'] as Map
        : const <String, dynamic>{};
    final fbMap = json['feedback_totals'] is Map
        ? json['feedback_totals'] as Map
        : const <String, dynamic>{};
    final sttMap = json['stt_usage'] is Map
        ? json['stt_usage'] as Map
        : const <String, dynamic>{};
    final rawWeek = json['weekly_volume'];
    final weekly = rawWeek is List
        ? rawWeek
            .whereType<Map<String, dynamic>>()
            .map(AdminDayVolume.fromJson)
            .toList(growable: false)
        : const <AdminDayVolume>[];
    return AdminMetrics(
      totalUsers: readInt('total_users'),
      allowlistedAdminCount: readInt('allowlisted_admin_count'),
      activeUsers24h: readInt('active_users_24h'),
      suspendedUsers: readInt('suspended_users'),
      totalRequests: readInt('total_requests'),
      dailyRequests: readInt('daily_requests'),
      dailyChats: readInt('daily_chats'),
      weeklyRequests: readInt('weekly_requests'),
      avgLatencyMs: readInt('avg_latency_ms'),
      p50LatencyMs: readInt('p50_latency_ms'),
      p95LatencyMs: readInt('p95_latency_ms'),
      p99LatencyMs: readInt('p99_latency_ms'),
      errorCount: readInt('error_count'),
      dailyErrorCount: readInt('daily_error_count'),
      errorRatePct: (json['error_rate_pct'] as num?)?.toDouble() ?? 0.0,
      totalTokens: readInt('total_tokens'),
      dailyTokens: readInt('daily_tokens'),
      totalEstCostUsd: (json['total_est_cost_usd'] as num?)?.toDouble() ?? 0.0,
      dailyEstCostUsd: (json['daily_est_cost_usd'] as num?)?.toDouble() ?? 0.0,
      ragHitPct: (toolMap['rag_pct'] as num?)?.toDouble() ?? 0.0,
      nkpHitPct: (toolMap['nkp_pct'] as num?)?.toDouble() ?? 0.0,
      webHitPct: (toolMap['web_pct'] as num?)?.toDouble() ?? 0.0,
      modelBreakdown: readMap('model_breakdown'),
      languageBreakdown: readMap('language_breakdown'),
      platformBreakdown: readMap('platform_breakdown'),
      appVersionBreakdown: readMap('app_version_breakdown'),
      errorCodeBreakdown: readMap('error_code_breakdown'),
      nodeBreakdown: readMap('node_breakdown'),
      clusterSynced: json['cluster_synced'] == true,
      feedbackUp: (fbMap['up'] as num?)?.toInt() ?? 0,
      feedbackDown: (fbMap['down'] as num?)?.toInt() ?? 0,
      feedbackFlagged: (fbMap['flagged'] as num?)?.toInt() ?? 0,
      feedbackOpenReview: (fbMap['open_review'] as num?)?.toInt() ?? 0,
      sttTotal: (sttMap['total'] as num?)?.toInt() ?? 0,
      sttGeminiHits: (sttMap['gemini_hits'] as num?)?.toInt() ?? 0,
      sttFallbackHits: (sttMap['fallback_hits'] as num?)?.toInt() ?? 0,
      peakDay: (json['peak_day'] ?? 'No traffic yet').toString(),
      uptimeSeconds: readInt('uptime_seconds'),
      weeklyVolume: weekly,
    );
  }
}

/// Real persistent runtime configuration stored in FastAPI SQLite.
@immutable
class AdminRuntimeConfig {
  final bool strictGrounding;
  final bool maintenanceMode;
  final double defaultTemperature;
  final int defaultMaxTokens;
  final int retentionDays;
  final String systemPromptOverride;

  const AdminRuntimeConfig({
    this.strictGrounding = false,
    this.maintenanceMode = false,
    this.defaultTemperature = 0.2,
    this.defaultMaxTokens = 2048,
    this.retentionDays = 30,
    this.systemPromptOverride = '',
  });

  AdminRuntimeConfig copyWith({
    bool? strictGrounding,
    bool? maintenanceMode,
    double? defaultTemperature,
    int? defaultMaxTokens,
    int? retentionDays,
    String? systemPromptOverride,
  }) {
    return AdminRuntimeConfig(
      strictGrounding: strictGrounding ?? this.strictGrounding,
      maintenanceMode: maintenanceMode ?? this.maintenanceMode,
      defaultTemperature: defaultTemperature ?? this.defaultTemperature,
      defaultMaxTokens: defaultMaxTokens ?? this.defaultMaxTokens,
      retentionDays: retentionDays ?? this.retentionDays,
      systemPromptOverride: systemPromptOverride ?? this.systemPromptOverride,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'strict_grounding': strictGrounding,
        'maintenance_mode': maintenanceMode,
        'default_temperature': defaultTemperature,
        'default_max_tokens': defaultMaxTokens,
        'retention_days': retentionDays,
        'system_prompt_override': systemPromptOverride,
      };

  factory AdminRuntimeConfig.fromJson(Map<String, dynamic> json) {
    return AdminRuntimeConfig(
      strictGrounding: json['strict_grounding'] == true,
      maintenanceMode: json['maintenance_mode'] == true,
      defaultTemperature:
          ((json['default_temperature'] as num?)?.toDouble() ?? 0.2)
              .clamp(0.0, 1.0),
      defaultMaxTokens: (json['default_max_tokens'] as num?)?.toInt() ?? 2048,
      retentionDays: (json['retention_days'] as num?)?.toInt() ?? 30,
      systemPromptOverride: (json['system_prompt_override'] ?? '').toString(),
    );
  }
}

/// Persisted audit/ingestion/config/error event row.
@immutable
class AdminAuditEvent {
  final int id;
  final String tsIso;
  final String code;
  final String title;
  final String actorEmail;
  final bool isAlert;

  const AdminAuditEvent({
    required this.id,
    required this.tsIso,
    required this.code,
    required this.title,
    this.actorEmail = '',
    this.isAlert = false,
  });

  factory AdminAuditEvent.fromJson(Map<String, dynamic> json) {
    return AdminAuditEvent(
      id: (json['id'] as num?)?.toInt() ?? 0,
      tsIso: (json['ts_iso'] ?? '').toString(),
      code: (json['code'] ?? 'INFO').toString(),
      title: (json['title'] ?? '').toString(),
      actorEmail: (json['actor_email'] ?? '').toString(),
      isAlert: json['is_alert'] == true,
    );
  }
}

/// Real Firebase user observed by the FastAPI backend (or allowlisted admin).
@immutable
class AdminObservedUser {
  final String uid;
  final String email;
  final String displayName;
  final bool emailVerified;
  final String accountStatus;
  final bool isAdmin;
  final bool suspended;
  final int requestCount;
  final int chatCount;
  final int totalTokens;
  final double estCostUsd;
  final String lastPlatform;
  final String lastAppVersion;
  final String lastLanguage;
  final int feedbackUp;
  final int feedbackDown;
  final int feedbackFlags;
  final List<String> providers;
  final String note;
  final String lastSeenAt;

  const AdminObservedUser({
    required this.uid,
    required this.email,
    required this.displayName,
    required this.emailVerified,
    required this.accountStatus,
    required this.isAdmin,
    required this.suspended,
    required this.requestCount,
    required this.chatCount,
    this.totalTokens = 0,
    this.estCostUsd = 0.0,
    this.lastPlatform = '',
    this.lastAppVersion = '',
    this.lastLanguage = '',
    this.feedbackUp = 0,
    this.feedbackDown = 0,
    this.feedbackFlags = 0,
    this.providers = const <String>[],
    this.note = '',
    this.lastSeenAt = '',
  });

  factory AdminObservedUser.fromJson(Map<String, dynamic> json) {
    final rawProv = json['providers'];
    return AdminObservedUser(
      uid: (json['uid'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      displayName: (json['display_name'] ?? '').toString(),
      emailVerified: json['email_verified'] == true,
      accountStatus: (json['account_status'] ?? 'ACTIVE').toString(),
      isAdmin: json['is_admin'] == true,
      suspended: json['suspended'] == true,
      requestCount: (json['request_count'] as num?)?.toInt() ?? 0,
      chatCount: (json['chat_count'] as num?)?.toInt() ?? 0,
      totalTokens: (json['total_tokens'] as num?)?.toInt() ?? 0,
      estCostUsd: (json['est_cost_usd'] as num?)?.toDouble() ?? 0.0,
      lastPlatform: (json['last_platform'] ?? '').toString(),
      lastAppVersion: (json['last_app_version'] ?? '').toString(),
      lastLanguage: (json['last_language'] ?? '').toString(),
      feedbackUp: (json['feedback_up'] as num?)?.toInt() ?? 0,
      feedbackDown: (json['feedback_down'] as num?)?.toInt() ?? 0,
      feedbackFlags: (json['feedback_flags'] as num?)?.toInt() ?? 0,
      providers: rawProv is List
          ? rawProv.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      note: (json['note'] ?? '').toString(),
      lastSeenAt: (json['last_seen_at'] ?? '').toString(),
    );
  }
}

/// Explicitly user-flagged or disliked response returned by `/api/v1/admin/feedback`.
@immutable
class AdminFeedbackItem {
  final int id;
  final String tsIso;
  final String userUid;
  final String userEmail;
  final String chatId;
  final String messageId;
  final String rating;
  final String reason;
  final String modelUsed;
  final String queryExcerpt;
  final String responseExcerpt;
  final List<String> citations;
  final bool resolved;
  final String resolutionNote;

  const AdminFeedbackItem({
    required this.id,
    required this.tsIso,
    this.userUid = '',
    required this.userEmail,
    this.chatId = '',
    this.messageId = '',
    required this.rating,
    required this.reason,
    required this.modelUsed,
    required this.queryExcerpt,
    required this.responseExcerpt,
    this.citations = const <String>[],
    required this.resolved,
    this.resolutionNote = '',
  });

  factory AdminFeedbackItem.fromJson(Map<String, dynamic> json) {
    return AdminFeedbackItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      tsIso: (json['ts_iso'] ?? '').toString(),
      userUid: (json['user_uid'] ?? '').toString(),
      userEmail: (json['user_email'] ?? '').toString(),
      chatId: (json['chat_id'] ?? '').toString(),
      messageId: (json['message_id'] ?? '').toString(),
      rating: (json['rating'] ?? 'flag').toString(),
      reason: (json['reason'] ?? '').toString(),
      modelUsed: (json['model_used'] ?? '').toString(),
      queryExcerpt: (json['query_excerpt'] ?? '').toString(),
      responseExcerpt: (json['response_excerpt'] ?? '').toString(),
      citations: _readStringList(json['citations']),
      resolved: json['resolved'] == true,
      resolutionNote: (json['resolution_note'] ?? '').toString(),
    );
  }
}

/// Firebase Auth record snapshot for a user returned by `/api/v1/admin/users/{uid}/detail`.
@immutable
class AdminUserAuthRecord {
  final String uid;
  final String email;
  final String displayName;
  final bool emailVerified;
  final bool disabled;
  final String phoneNumber;
  final String photoUrl;
  final List<String> providers;
  final Map<String, dynamic> customClaims;
  final int? creationMs;
  final int? lastSignInMs;
  final int? lastRefreshMs;
  final int? tokensValidAfterMs;

  const AdminUserAuthRecord({
    required this.uid,
    this.email = '',
    this.displayName = '',
    this.emailVerified = false,
    this.disabled = false,
    this.phoneNumber = '',
    this.photoUrl = '',
    this.providers = const <String>[],
    this.customClaims = const <String, dynamic>{},
    this.creationMs,
    this.lastSignInMs,
    this.lastRefreshMs,
    this.tokensValidAfterMs,
  });

  factory AdminUserAuthRecord.fromJson(Map<String, dynamic> json) {
    return AdminUserAuthRecord(
      uid: _readString(json, 'uid'),
      email: _readString(json, 'email'),
      displayName: _readString(json, 'display_name'),
      emailVerified: _readBool(json, 'email_verified'),
      disabled: _readBool(json, 'disabled'),
      phoneNumber: _readString(json, 'phone_number'),
      photoUrl: _readString(json, 'photo_url'),
      providers: _readStringList(json['providers']),
      customClaims: _readDynamicMap(json['custom_claims']),
      creationMs: _readNullableInt(json, 'creation_ms'),
      lastSignInMs: _readNullableInt(json, 'last_sign_in_ms'),
      lastRefreshMs: _readNullableInt(json, 'last_refresh_ms'),
      tokensValidAfterMs: _readNullableInt(json, 'tokens_valid_after_ms'),
    );
  }
}

/// Per-user aggregated usage, latency, STT, and breakdown metrics.
@immutable
class AdminUserUsageSummary {
  final int totalRequests;
  final int totalChats;
  final int totalTokens;
  final double totalEstCostUsd;
  final int errorCount;
  final int avgLatencyMs;
  final int p95LatencyMs;
  final int sttTotal;
  final int sttGeminiHits;
  final int sttFallbackHits;
  final Map<String, int> modelBreakdown;
  final Map<String, int> languageBreakdown;
  final Map<String, int> platformBreakdown;
  final Map<String, int> appVersionBreakdown;
  final Map<String, int> errorCodeBreakdown;

  const AdminUserUsageSummary({
    this.totalRequests = 0,
    this.totalChats = 0,
    this.totalTokens = 0,
    this.totalEstCostUsd = 0.0,
    this.errorCount = 0,
    this.avgLatencyMs = 0,
    this.p95LatencyMs = 0,
    this.sttTotal = 0,
    this.sttGeminiHits = 0,
    this.sttFallbackHits = 0,
    this.modelBreakdown = const <String, int>{},
    this.languageBreakdown = const <String, int>{},
    this.platformBreakdown = const <String, int>{},
    this.appVersionBreakdown = const <String, int>{},
    this.errorCodeBreakdown = const <String, int>{},
  });

  factory AdminUserUsageSummary.fromJson(Map<String, dynamic> json) {
    final sttMap = _readDynamicMap(json['stt_usage']);
    return AdminUserUsageSummary(
      totalRequests: _readInt(json, 'total_requests'),
      totalChats: _readInt(json, 'total_chats'),
      totalTokens: _readInt(json, 'total_tokens'),
      totalEstCostUsd: _readDouble(json, 'total_est_cost_usd'),
      errorCount: _readInt(json, 'error_count'),
      avgLatencyMs: _readInt(json, 'avg_latency_ms'),
      p95LatencyMs: _readInt(json, 'p95_latency_ms'),
      sttTotal: json['stt_total'] != null
          ? _readInt(json, 'stt_total')
          : _readInt(sttMap, 'total'),
      sttGeminiHits: json['stt_gemini_hits'] != null
          ? _readInt(json, 'stt_gemini_hits')
          : json['gemini_hits'] != null
              ? _readInt(json, 'gemini_hits')
              : _readInt(sttMap, 'gemini_hits'),
      sttFallbackHits: json['stt_fallback_hits'] != null
          ? _readInt(json, 'stt_fallback_hits')
          : json['fallback_hits'] != null
              ? _readInt(json, 'fallback_hits')
              : _readInt(sttMap, 'fallback_hits'),
      modelBreakdown: _readIntMap(json['model_breakdown']),
      languageBreakdown: _readIntMap(json['language_breakdown']),
      platformBreakdown: _readIntMap(json['platform_breakdown']),
      appVersionBreakdown: _readIntMap(json['app_version_breakdown']),
      errorCodeBreakdown: _readIntMap(json['error_code_breakdown']),
    );
  }
}

/// Single API telemetry event recorded for a user.
@immutable
class AdminUserApiEvent {
  final int id;
  final String tsIso;
  final String method;
  final String path;
  final int statusCode;
  final int latencyMs;
  final String appVersion;
  final String platform;
  final String language;
  final String modelUsed;
  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final double estCostUsd;
  final bool usedRag;
  final bool usedNkp;
  final bool usedWeb;
  final String errorCode;
  final String detail;

  const AdminUserApiEvent({
    required this.id,
    this.tsIso = '',
    this.method = '',
    this.path = '',
    this.statusCode = 0,
    this.latencyMs = 0,
    this.appVersion = '',
    this.platform = '',
    this.language = '',
    this.modelUsed = '',
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.totalTokens = 0,
    this.estCostUsd = 0.0,
    this.usedRag = false,
    this.usedNkp = false,
    this.usedWeb = false,
    this.errorCode = '',
    this.detail = '',
  });

  factory AdminUserApiEvent.fromJson(Map<String, dynamic> json) {
    return AdminUserApiEvent(
      id: _readInt(json, 'id'),
      tsIso: _readString(json, 'ts_iso'),
      method: _readString(json, 'method'),
      path: _readString(json, 'path'),
      statusCode: _readInt(json, 'status_code'),
      latencyMs: _readInt(json, 'latency_ms'),
      appVersion: _readString(json, 'app_version'),
      platform: _readString(json, 'platform'),
      language: _readString(json, 'language'),
      modelUsed: _readString(json, 'model_used'),
      promptTokens: _readInt(json, 'prompt_tokens'),
      completionTokens: _readInt(json, 'completion_tokens'),
      totalTokens: _readInt(json, 'total_tokens'),
      estCostUsd: _readDouble(json, 'est_cost_usd'),
      usedRag: _readBool(json, 'used_rag'),
      usedNkp: _readBool(json, 'used_nkp'),
      usedWeb: _readBool(json, 'used_web'),
      errorCode: _readString(json, 'error_code'),
      detail: _readString(json, 'detail'),
    );
  }
}

/// Single speech-to-text event recorded for a user.
@immutable
class AdminUserSttEvent {
  final int id;
  final String tsIso;
  final String modelUsed;
  final String mode;
  final String locale;
  final int latencyMs;
  final bool usedFallback;
  final bool ok;

  const AdminUserSttEvent({
    required this.id,
    this.tsIso = '',
    this.modelUsed = '',
    this.mode = '',
    this.locale = '',
    this.latencyMs = 0,
    this.usedFallback = false,
    this.ok = true,
  });

  factory AdminUserSttEvent.fromJson(Map<String, dynamic> json) {
    return AdminUserSttEvent(
      id: _readInt(json, 'id'),
      tsIso: _readString(json, 'ts_iso'),
      modelUsed: _readString(json, 'model_used'),
      mode: _readString(json, 'mode'),
      locale: _readString(json, 'locale'),
      latencyMs: _readInt(json, 'latency_ms'),
      usedFallback: _readBool(json, 'used_fallback'),
      ok: json['ok'] == null ? true : _readBool(json, 'ok'),
    );
  }
}

/// Full message and metadata record inspected for an admin user chat.
@immutable
class AdminUserMessageItem {
  final String id;
  final String sender;
  final String content;
  final String createdAt;
  final List<String> citations;
  final List<Map<String, dynamic>> citationDetails;
  final List<Map<String, dynamic>> nkpPrecedents;
  final List<String> toolSteps;
  final List<Map<String, dynamic>> takeaways;
  final String thinking;
  final bool usedRag;
  final bool usedNkp;
  final bool hasCanvasDoc;
  final String canvasDocId;
  final String feedback;
  final bool flagged;
  final Map<String, dynamic> rawMeta;

  const AdminUserMessageItem({
    required this.id,
    this.sender = '',
    this.content = '',
    this.createdAt = '',
    this.citations = const <String>[],
    this.citationDetails = const <Map<String, dynamic>>[],
    this.nkpPrecedents = const <Map<String, dynamic>>[],
    this.toolSteps = const <String>[],
    this.takeaways = const <Map<String, dynamic>>[],
    this.thinking = '',
    this.usedRag = false,
    this.usedNkp = false,
    this.hasCanvasDoc = false,
    this.canvasDocId = '',
    this.feedback = '',
    this.flagged = false,
    this.rawMeta = const <String, dynamic>{},
  });

  factory AdminUserMessageItem.fromJson(Map<String, dynamic> json) {
    return AdminUserMessageItem(
      id: _readString(json, 'id'),
      sender: _readString(json, 'sender'),
      content: _readString(json, 'content'),
      createdAt: _readString(json, 'createdAt'),
      citations: _readStringList(json['citations']),
      citationDetails: _readMapList(json['citationDetails']),
      nkpPrecedents: _readMapList(json['nkpPrecedents']),
      toolSteps: _readStringList(json['toolSteps']),
      takeaways: _readTakeawayList(json['takeaways']),
      thinking: _readString(json, 'thinking'),
      usedRag: _readBool(json, 'usedRag'),
      usedNkp: _readBool(json, 'usedNkp'),
      hasCanvasDoc: _readBool(json, 'hasCanvasDoc'),
      canvasDocId: _readString(json, 'canvasDocId'),
      feedback: _readString(json, 'feedback'),
      flagged: _readBool(json, 'flagged'),
      rawMeta: _readDynamicMap(json['raw_meta']),
    );
  }
}

/// Firestore chat thread summary and optional loaded messages for a user.
@immutable
class AdminUserChatThread {
  final String id;
  final String title;
  final String lastMessage;
  final bool pinned;
  final String language;
  final String createdAt;
  final String updatedAt;
  final int messageCount;
  final List<AdminUserMessageItem> messages;

  const AdminUserChatThread({
    required this.id,
    this.title = '',
    this.lastMessage = '',
    this.pinned = false,
    this.language = '',
    this.createdAt = '',
    this.updatedAt = '',
    this.messageCount = 0,
    this.messages = const <AdminUserMessageItem>[],
  });

  factory AdminUserChatThread.fromJson(Map<String, dynamic> json) {
    final messages = List<AdminUserMessageItem>.unmodifiable(
      _readMapList(json['messages']).map(AdminUserMessageItem.fromJson),
    );
    return AdminUserChatThread(
      id: _readString(json, 'id'),
      title: _readString(json, 'title'),
      lastMessage: _readString(json, 'lastMessage'),
      pinned: _readBool(json, 'pinned'),
      language: _readString(json, 'language'),
      createdAt: _readString(json, 'createdAt'),
      updatedAt: _readString(json, 'updatedAt'),
      messageCount: json['message_count'] != null
          ? _readInt(json, 'message_count')
          : messages.length,
      messages: messages,
    );
  }
}

/// Drafted legal canvas document metadata and markdown content for a user.
@immutable
class AdminUserCanvasDoc {
  final String id;
  final String title;
  final String docType;
  final String language;
  final int wordCount;
  final String summary;
  final List<String> citations;
  final String chatId;
  final String updatedAt;
  final String contentMarkdown;

  const AdminUserCanvasDoc({
    required this.id,
    this.title = '',
    this.docType = '',
    this.language = '',
    this.wordCount = 0,
    this.summary = '',
    this.citations = const <String>[],
    this.chatId = '',
    this.updatedAt = '',
    this.contentMarkdown = '',
  });

  factory AdminUserCanvasDoc.fromJson(Map<String, dynamic> json) {
    return AdminUserCanvasDoc(
      id: _readString(json, 'id'),
      title: _readString(json, 'title'),
      docType: _readString(json, 'docType'),
      language: _readString(json, 'language'),
      wordCount: _readInt(json, 'wordCount'),
      summary: _readString(json, 'summary'),
      citations: _readStringList(json['citations']),
      chatId: _readString(json, 'chatId'),
      updatedAt: _readString(json, 'updatedAt'),
      contentMarkdown: _readString(json, 'contentMarkdown'),
    );
  }
}

/// Curated user profile or saved memory entry from `HermesMemoryStore`.
@immutable
class AdminUserMemoryItem {
  final String id;
  final String bucket;
  final String content;
  final bool pinned;
  final String source;
  final String kind;
  final int priorityPct;
  final String eventDate;
  final bool isPast;
  final int accessCount;
  final String displayDate;
  final String createdAt;
  final String updatedAt;

  const AdminUserMemoryItem({
    required this.id,
    this.bucket = '',
    this.content = '',
    this.pinned = false,
    this.source = '',
    this.kind = '',
    this.priorityPct = 0,
    this.eventDate = '',
    this.isPast = false,
    this.accessCount = 0,
    this.displayDate = '',
    this.createdAt = '',
    this.updatedAt = '',
  });

  factory AdminUserMemoryItem.fromJson(Map<String, dynamic> json) {
    return AdminUserMemoryItem(
      id: _readString(json, 'id'),
      bucket: _readString(json, 'bucket'),
      content: _readString(json, 'content'),
      pinned: _readBool(json, 'pinned'),
      source: _readString(json, 'source'),
      kind: _readString(json, 'kind'),
      priorityPct: _readInt(json, 'priority_pct'),
      eventDate: _readString(json, 'event_date'),
      isPast: _readBool(json, 'is_past'),
      accessCount: _readInt(json, 'access_count'),
      displayDate: _readString(json, 'display_date'),
      createdAt: _readString(json, 'created_at'),
      updatedAt: _readString(json, 'updated_at'),
    );
  }
}

/// Episodic FTS5 memory turn row joined with its priority score and event date.
@immutable
class AdminUserMemoryTurn {
  final String chatId;
  final String role;
  final String content;
  final String createdAt;
  final int priorityPct;
  final String eventDate;

  const AdminUserMemoryTurn({
    this.chatId = '',
    this.role = '',
    this.content = '',
    this.createdAt = '',
    this.priorityPct = 0,
    this.eventDate = '',
  });

  factory AdminUserMemoryTurn.fromJson(Map<String, dynamic> json) {
    return AdminUserMemoryTurn(
      chatId: _readString(json, 'chat_id'),
      role: _readString(json, 'role'),
      content: _readString(json, 'content'),
      createdAt: _readString(json, 'created_at'),
      priorityPct: _readInt(json, 'priority_pct'),
      eventDate: _readString(json, 'event_date'),
    );
  }
}

/// Court case record and hearing/outcome events for a user.
@immutable
class AdminUserCaseItem {
  final String id;
  final String caseNo;
  final String title;
  final String court;
  final String parties;
  final String caseType;
  final String nextDate;
  final String dateKind;
  final String status;
  final String notes;
  final List<Map<String, dynamic>> events;

  const AdminUserCaseItem({
    required this.id,
    this.caseNo = '',
    this.title = '',
    this.court = '',
    this.parties = '',
    this.caseType = '',
    this.nextDate = '',
    this.dateKind = '',
    this.status = '',
    this.notes = '',
    this.events = const <Map<String, dynamic>>[],
  });

  factory AdminUserCaseItem.fromJson(Map<String, dynamic> json) {
    return AdminUserCaseItem(
      id: _readString(json, 'id'),
      caseNo: _readString(json, 'case_no'),
      title: _readString(json, 'title'),
      court: _readString(json, 'court'),
      parties: _readString(json, 'parties'),
      caseType: _readString(json, 'case_type'),
      nextDate: _readString(json, 'next_date'),
      dateKind: _readString(json, 'date_kind'),
      status: _readString(json, 'status'),
      notes: _readString(json, 'notes'),
      events: _readMapList(json['events']),
    );
  }
}

/// Complete 360-degree user inspection payload from `GET /api/v1/admin/users/{uid}/detail`.
@immutable
class AdminUserDetail {
  final String uid;
  final AdminObservedUser profile;
  final AdminUserAuthRecord? authRecord;
  final AdminUserUsageSummary usage;
  final List<AdminUserApiEvent> apiEvents;
  final List<AdminUserSttEvent> sttEvents;
  final List<AdminFeedbackItem> feedback;
  final List<AdminUserMemoryItem> userMemory;
  final List<AdminUserMemoryItem> savedMemory;
  final Map<String, dynamic> memoryPrefs;
  final List<AdminUserMemoryTurn> memoryRecentTurns;
  final List<AdminUserCaseItem> cases;
  final List<AdminUserChatThread> chats;
  final List<AdminUserCanvasDoc> canvasDocs;
  final bool firestoreConnected;

  const AdminUserDetail({
    required this.uid,
    required this.profile,
    this.authRecord,
    this.usage = const AdminUserUsageSummary(),
    this.apiEvents = const <AdminUserApiEvent>[],
    this.sttEvents = const <AdminUserSttEvent>[],
    this.feedback = const <AdminFeedbackItem>[],
    this.userMemory = const <AdminUserMemoryItem>[],
    this.savedMemory = const <AdminUserMemoryItem>[],
    this.memoryPrefs = const <String, dynamic>{},
    this.memoryRecentTurns = const <AdminUserMemoryTurn>[],
    this.cases = const <AdminUserCaseItem>[],
    this.chats = const <AdminUserChatThread>[],
    this.canvasDocs = const <AdminUserCanvasDoc>[],
    this.firestoreConnected = false,
  });

  factory AdminUserDetail.fromJson(Map<String, dynamic> json) {
    final uid = _readString(json, 'uid');
    final profileMap = _readDynamicMap(json['profile']);
    final mergedProfile = profileMap.isNotEmpty
        ? profileMap
        : <String, dynamic>{'uid': uid};
    final authMap = json['auth_record'] is Map
        ? _readDynamicMap(json['auth_record'])
        : null;
    final usageMap = _readDynamicMap(json['usage']);
    final memoryMap = _readDynamicMap(json['memory']);

    return AdminUserDetail(
      uid: uid,
      profile: AdminObservedUser.fromJson(mergedProfile),
      authRecord:
          authMap != null ? AdminUserAuthRecord.fromJson(authMap) : null,
      usage: AdminUserUsageSummary.fromJson(usageMap),
      apiEvents: List<AdminUserApiEvent>.unmodifiable(
        _readMapList(json['api_events']).map(AdminUserApiEvent.fromJson),
      ),
      sttEvents: List<AdminUserSttEvent>.unmodifiable(
        _readMapList(json['stt_events']).map(AdminUserSttEvent.fromJson),
      ),
      feedback: List<AdminFeedbackItem>.unmodifiable(
        _readMapList(json['feedback']).map(AdminFeedbackItem.fromJson),
      ),
      userMemory: List<AdminUserMemoryItem>.unmodifiable(
        _readMapList(memoryMap['user_entries'])
            .map(AdminUserMemoryItem.fromJson),
      ),
      savedMemory: List<AdminUserMemoryItem>.unmodifiable(
        _readMapList(memoryMap['memory_entries'])
            .map(AdminUserMemoryItem.fromJson),
      ),
      memoryPrefs: _readDynamicMap(memoryMap['prefs']),
      memoryRecentTurns: List<AdminUserMemoryTurn>.unmodifiable(
        _readMapList(memoryMap['recent_turns'])
            .map(AdminUserMemoryTurn.fromJson),
      ),
      cases: List<AdminUserCaseItem>.unmodifiable(
        _readMapList(json['cases']).map(AdminUserCaseItem.fromJson),
      ),
      chats: List<AdminUserChatThread>.unmodifiable(
        _readMapList(json['chats']).map(AdminUserChatThread.fromJson),
      ),
      canvasDocs: List<AdminUserCanvasDoc>.unmodifiable(
        _readMapList(json['canvas_docs']).map(AdminUserCanvasDoc.fromJson),
      ),
      firestoreConnected: _readBool(json, 'firestore_connected'),
    );
  }
}

/// Combined live dashboard response returned by `GET /api/v1/admin/telemetry`.
@immutable
class AdminDashboardData {
  final AdminTelemetrySnapshot health;
  final AdminMetrics metrics;
  final AdminRuntimeConfig config;
  final List<AdminAuditEvent> recentEvents;
  final bool firebaseAdminSdkConfigured;
  final String firebaseAdminStatusNote;
  final bool firebaseStateSyncEnabled;
  final String firebaseStateSyncNote;
  final String nodeId;
  final String corpusVersion;
  final Map<String, dynamic> sttPool;

  const AdminDashboardData({
    required this.health,
    required this.metrics,
    required this.config,
    required this.recentEvents,
    this.firebaseAdminSdkConfigured = false,
    this.firebaseAdminStatusNote = '',
    this.firebaseStateSyncEnabled = false,
    this.firebaseStateSyncNote = '',
    this.nodeId = '',
    this.corpusVersion = '',
    this.sttPool = const <String, dynamic>{},
  });

  factory AdminDashboardData.fromJson(
    Map<String, dynamic> json, {
    required int healthLatencyMs,
  }) {
    final healthMap = json['health'] is Map<String, dynamic>
        ? json['health'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final metricsMap = json['metrics'] is Map<String, dynamic>
        ? json['metrics'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final configMap = json['config'] is Map<String, dynamic>
        ? json['config'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawEvents = json['recent_events'];
    final events = rawEvents is List
        ? rawEvents
            .whereType<Map<String, dynamic>>()
            .map(AdminAuditEvent.fromJson)
            .toList(growable: false)
        : const <AdminAuditEvent>[];
    final sttMap = json['stt_pool'] is Map<String, dynamic>
        ? json['stt_pool'] as Map<String, dynamic>
        : const <String, dynamic>{};

    return AdminDashboardData(
      health: AdminTelemetrySnapshot.fromJson(
        healthMap,
        healthLatencyMs: healthLatencyMs,
      ),
      metrics: AdminMetrics.fromJson(metricsMap),
      config: AdminRuntimeConfig.fromJson(configMap),
      recentEvents: events,
      firebaseAdminSdkConfigured:
          json['firebase_admin_sdk_configured'] == true,
      firebaseAdminStatusNote:
          (json['firebase_admin_status_note'] ?? '').toString(),
      firebaseStateSyncEnabled:
          json['firebase_state_sync_enabled'] == true,
      firebaseStateSyncNote:
          (json['firebase_state_sync_note'] ?? '').toString(),
      nodeId: (json['node_id'] ?? '').toString(),
      corpusVersion: (json['corpus_version'] ?? '').toString(),
      sttPool: sttMap,
    );
  }
}

/// Metadata entry returned by FastAPI `GET /api/v1/corpus` (`US-54`).
@immutable
class AdminCorpusDocument {
  final String docId;
  final String title;
  final String? actName;
  final String category;
  final String language;
  final String? fileName;
  final int fileSizeBytes;
  final int pageCount;
  final int chunksCount;
  final String status;

  const AdminCorpusDocument({
    required this.docId,
    required this.title,
    this.actName,
    required this.category,
    required this.language,
    this.fileName,
    required this.fileSizeBytes,
    required this.pageCount,
    required this.chunksCount,
    required this.status,
  });

  factory AdminCorpusDocument.fromJson(Map<String, dynamic> json) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    return AdminCorpusDocument(
      docId: (json['doc_id'] ?? '').toString(),
      title: (json['title'] ?? 'Untitled Document').toString(),
      actName: json['act_name']?.toString(),
      category: (json['category'] ?? 'OTHER').toString(),
      language: (json['language'] ?? 'EN').toString(),
      fileName: json['file_name']?.toString(),
      fileSizeBytes: readInt('file_size_bytes'),
      pageCount: readInt('page_count'),
      chunksCount: readInt('chunks_count'),
      status: (json['status'] ?? 'INDEXED').toString(),
    );
  }
}

/// Response returned by `/api/v1/ingest/file` and `/api/v1/ingest/reindex`.
@immutable
class AdminIngestResult {
  final String status;
  final String? docId;
  final String? title;
  final int chunksIndexed;
  final bool deduplicated;
  final String message;
  final List<String> errors;

  const AdminIngestResult({
    required this.status,
    this.docId,
    this.title,
    required this.chunksIndexed,
    required this.deduplicated,
    required this.message,
    this.errors = const <String>[],
  });

  bool get isSuccess => status.toLowerCase() != 'error' && errors.isEmpty;

  factory AdminIngestResult.fromJson(Map<String, dynamic> json) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    final rawErrors = json['errors'];
    final errors = rawErrors is List
        ? rawErrors.map((e) => e.toString()).toList(growable: false)
        : const <String>[];

    return AdminIngestResult(
      status: (json['status'] ?? 'ok').toString(),
      docId: json['doc_id']?.toString(),
      title: json['title']?.toString(),
      chunksIndexed: readInt('chunks_indexed'),
      deduplicated: json['deduplicated'] == true,
      message: (json['message'] ?? '').toString(),
      errors: errors,
    );
  }
}

/// Client for Admin telemetry (`US-53`), RAG corpus management (`US-54`),
/// observed user governance, audit logs, and live runtime config.
class AdminBackendService {
  final String? _explicitBaseUrl;
  final Future<AdminTelemetrySnapshot> Function()? _healthFetcher;
  final Future<AdminDashboardData> Function()? _dashboardFetcher;
  final Future<List<AdminCorpusDocument>> Function()? _corpusFetcher;
  final Future<List<AdminObservedUser>> Function({
    required String query,
    required String status,
  })? _usersFetcher;
  final Future<AdminUserDetail> Function(String uid)? _userDetailFetcher;
  final Future<AdminObservedUser> Function({
    required String uid,
    bool? suspended,
    String? note,
  })? _userUpdater;
  final Future<AdminRuntimeConfig> Function(Map<String, dynamic> patch)?
      _configUpdater;
  final Future<Map<String, dynamic>> Function()? _logPruner;
  final Future<AdminIngestResult> Function()? _reindexRunner;
  final Future<AdminIngestResult> Function({
    required String fileName,
    required List<int> bytes,
    required String category,
    String? actName,
    String? language,
    bool forceReindex,
  })? _fileUploader;
  final Future<bool> Function(String docId)? _documentDeleter;

  AdminBackendService({
    String? baseUrl,
    this._healthFetcher,
    this._dashboardFetcher,
    this._corpusFetcher,
    this._usersFetcher,
    this._userDetailFetcher,
    this._userUpdater,
    this._configUpdater,
    this._logPruner,
    this._reindexRunner,
    this._fileUploader,
    this._documentDeleter,
  }) : _explicitBaseUrl = baseUrl?.trim().isNotEmpty == true
            ? baseUrl!.trim().replaceAll(RegExp(r'/+$'), '')
            : null;

  String get _baseUrl =>
      _explicitBaseUrl ?? BackendDiscovery.bestImmediateUrl();

  /// Fetches full live dashboard payload from `GET /api/v1/admin/telemetry`.
  Future<AdminDashboardData> fetchAdminDashboard({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final override = _dashboardFetcher;
    if (override != null) {
      return override();
    }
    if (_healthFetcher != null) {
      final snap = await _healthFetcher();
      return AdminDashboardData(
        health: snap,
        metrics: const AdminMetrics(),
        config: const AdminRuntimeConfig(),
        recentEvents: const <AdminAuditEvent>[],
      );
    }

    Future<AdminDashboardData> request(String baseUrl) async {
      final client = WakilHttpClient.instance(connectionTimeout: timeout);
      final sw = Stopwatch()..start();
      try {
        final req = await client
            .getUrl(Uri.parse('$baseUrl/api/v1/admin/telemetry'))
            .timeout(timeout);
        await BackendAuthHeaders.applyTo(req.headers);
        final res = await req.close().timeout(timeout);
        final body = await res.transform(utf8.decoder).join().timeout(timeout);
        sw.stop();
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw HttpException(_extractError(body, res.statusCode));
        }
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Unexpected /admin/telemetry payload.');
        }
        return AdminDashboardData.fromJson(
          decoded,
          healthLatencyMs: sw.elapsedMilliseconds,
        );
      } finally {
        if (!WakilHttpClient.isShared(client)) {
          client.close(force: true);
        }
      }
    }

    try {
      return await request(_baseUrl);
    } catch (e) {
      if (_explicitBaseUrl != null ||
          !BackendDiscovery.isFailoverWorthyError(e)) {
        rethrow;
      }
      final failed = _baseUrl;
      final refreshed = await BackendDiscovery.failoverFrom(
        failed,
        timeout: timeout,
        cause: e,
      );
      if (refreshed == null || refreshed == failed) rethrow;
      return request(refreshed);
    }
  }

  /// Measures `GET /health` latency and parses live subsystem telemetry.
  Future<AdminTelemetrySnapshot> fetchHealth({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final override = _healthFetcher;
    if (override != null) {
      return override();
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    final sw = Stopwatch()..start();
    try {
      final req = await client
          .getUrl(Uri.parse('$_baseUrl/health'))
          .timeout(timeout);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      sw.stop();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('Health probe returned HTTP ${res.statusCode}');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected /health payload.');
      }
      return AdminTelemetrySnapshot.fromJson(
        decoded,
        healthLatencyMs: sw.elapsedMilliseconds,
      );
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Lists real observed Firebase users + allowlisted admins.
  Future<List<AdminObservedUser>> listUsers({
    String query = '',
    String status = 'all',
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _usersFetcher;
    if (override != null) {
      return override(query: query, status: status);
    }
    final uri = Uri.parse('$_baseUrl/api/v1/admin/users').replace(
      queryParameters: <String, String>{
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'status': status,
      },
    );
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      final list = decoded is Map<String, dynamic> ? decoded['users'] : null;
      if (list is! List) return const <AdminObservedUser>[];
      return list
          .whereType<Map<String, dynamic>>()
          .map(AdminObservedUser.fromJson)
          .toList(growable: false);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Fetches full 360-degree user detail from `GET /api/v1/admin/users/{uid}/detail`.
  Future<AdminUserDetail> fetchUserDetail(
    String uid, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final override = _userDetailFetcher;
    if (override != null) {
      return override(uid);
    }
    final encodedUid = Uri.encodeComponent(uid);
    final decoded = await _getJsonMap(
      '/api/v1/admin/users/$encodedUid/detail',
      timeout: timeout,
      formatError: 'Unexpected /admin/users/detail payload.',
    );
    return AdminUserDetail.fromJson(decoded);
  }

  /// Fetches full message history for one user chat from
  /// `GET /api/v1/admin/users/{uid}/chats/{chatId}`.
  Future<List<AdminUserMessageItem>> fetchUserChatMessages(
    String uid,
    String chatId, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final encodedUid = Uri.encodeComponent(uid);
    final encodedChatId = Uri.encodeComponent(chatId);
    final decoded = await _getJsonMap(
      '/api/v1/admin/users/$encodedUid/chats/$encodedChatId',
      timeout: timeout,
      formatError: 'Unexpected /admin/users/chats payload.',
    );
    return List<AdminUserMessageItem>.unmodifiable(
      _readMapList(decoded['messages']).map(AdminUserMessageItem.fromJson),
    );
  }

  /// Executes an authenticated GET returning a JSON object, failing over via
  /// [BackendDiscovery] when no explicit base URL is pinned.
  Future<Map<String, dynamic>> _getJsonMap(
    String path, {
    Duration timeout = const Duration(seconds: 12),
    String formatError = 'Unexpected JSON response payload.',
  }) async {
    Future<Map<String, dynamic>> request(String baseUrl) async {
      final client = WakilHttpClient.instance(connectionTimeout: timeout);
      try {
        final req = await client
            .getUrl(Uri.parse('$baseUrl$path'))
            .timeout(timeout);
        await BackendAuthHeaders.applyTo(req.headers);
        final res = await req.close().timeout(timeout);
        final body = await res.transform(utf8.decoder).join().timeout(timeout);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw HttpException(_extractError(body, res.statusCode));
        }
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          throw FormatException(formatError);
        }
        return decoded;
      } finally {
        if (!WakilHttpClient.isShared(client)) {
          client.close(force: true);
        }
      }
    }

    try {
      return await request(_baseUrl);
    } catch (e) {
      if (_explicitBaseUrl != null ||
          !BackendDiscovery.isFailoverWorthyError(e)) {
        rethrow;
      }
      final failed = _baseUrl;
      final refreshed = await BackendDiscovery.failoverFrom(
        failed,
        timeout: timeout,
        cause: e,
      );
      if (refreshed == null || refreshed == failed) rethrow;
      return request(refreshed);
    }
  }

  /// Updates user suspension state or moderation note.
  Future<AdminObservedUser> updateUser(
    String uid, {
    bool? suspended,
    String? note,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _userUpdater;
    if (override != null) {
      return override(uid: uid, suspended: suspended, note: note);
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final encodedUid = Uri.encodeComponent(uid);
      final req = await client
          .patchUrl(Uri.parse('$_baseUrl/api/v1/admin/users/$encodedUid'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      final payload = <String, dynamic>{
        'suspended': ?suspended,
        'note': ?note,
      };
      req.add(utf8.encode(jsonEncode(payload)));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected user update response.');
      }
      return AdminObservedUser.fromJson(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Persists runtime config (`strict_grounding`, `maintenance_mode`, etc.).
  Future<AdminRuntimeConfig> updateConfig(
    Map<String, dynamic> patch, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _configUpdater;
    if (override != null) {
      return override(patch);
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final req = await client
          .patchUrl(Uri.parse('$_baseUrl/api/v1/admin/config'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode(jsonEncode(patch)));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected config response.');
      }
      return AdminRuntimeConfig.fromJson(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Purges old telemetry/audit rows per `retention_days`.
  Future<Map<String, dynamic>> pruneLogs({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final override = _logPruner;
    if (override != null) {
      return override();
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/admin/logs/prune'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode('{}'));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Lists indexed documents via admin-only `GET /api/v1/corpus`.
  Future<List<AdminCorpusDocument>> listCorpus({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _corpusFetcher;
    if (override != null) {
      return override();
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final req = await client
          .getUrl(Uri.parse('$_baseUrl/api/v1/corpus'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      final list = decoded is Map<String, dynamic> ? decoded['documents'] : null;
      if (list is! List) return const <AdminCorpusDocument>[];
      return list
          .whereType<Map<String, dynamic>>()
          .map(AdminCorpusDocument.fromJson)
          .toList(growable: false);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Triggers `POST /api/v1/ingest/reindex` to rebuild Qdrant + BM25.
  Future<AdminIngestResult> reindexCorpus({
    Duration timeout = const Duration(seconds: 180),
  }) async {
    final override = _reindexRunner;
    if (override != null) {
      return override();
    }
    final client = WakilHttpClient.instance(connectionTimeout: const Duration(seconds: 8));
    try {
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/ingest/reindex'))
          .timeout(const Duration(seconds: 8));
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode('{}'));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected reindex response.');
      }
      return AdminIngestResult.fromJson(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Uploads and indexes a legal file via multipart `POST /api/v1/ingest/file`.
  Future<AdminIngestResult> uploadCorpusFile({
    required String fileName,
    required List<int> bytes,
    String category = 'CODES',
    String? actName,
    String? language,
    bool forceReindex = false,
    Duration timeout = const Duration(seconds: 180),
  }) async {
    final override = _fileUploader;
    if (override != null) {
      return override(
        fileName: fileName,
        bytes: bytes,
        category: category,
        actName: actName,
        language: language,
        forceReindex: forceReindex,
      );
    }

    final boundary = '----WakilAdmin${DateTime.now().microsecondsSinceEpoch}';
    final payload = BytesBuilder(copy: false);

    void addField(String name, String value) {
      payload.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="$name"\r\n\r\n'
          '$value\r\n',
        ),
      );
    }

    final safeName = fileName.replaceAll(RegExp(r'["\r\n\\/]'), '_');
    addField('category', category);
    if (actName != null && actName.trim().isNotEmpty) {
      addField('act_name', actName.trim());
    }
    if (language != null && language.trim().isNotEmpty) {
      addField('language', language.trim());
    }
    addField('force_reindex', forceReindex ? 'true' : 'false');

    payload.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$safeName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    payload.add(bytes);
    payload.add(utf8.encode('\r\n--$boundary--\r\n'));

    final bodyBytes = payload.takeBytes();
    final client = WakilHttpClient.instance(connectionTimeout: const Duration(seconds: 10));
    try {
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/ingest/file'))
          .timeout(const Duration(seconds: 10));
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set(
        'content-type',
        'multipart/form-data; boundary=$boundary',
      );
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);

      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected upload response.');
      }
      return AdminIngestResult.fromJson(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Removes a document via `DELETE /api/v1/corpus/{docId}`.
  Future<bool> deleteCorpusDocument(
    String docId, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final override = _documentDeleter;
    if (override != null) {
      return override(docId);
    }
    final client = WakilHttpClient.instance(connectionTimeout: const Duration(seconds: 8));
    try {
      final encodedId = Uri.encodeComponent(docId);
      final req = await client
          .deleteUrl(Uri.parse('$_baseUrl/api/v1/corpus/$encodedId'))
          .timeout(const Duration(seconds: 8));
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded['deleted'] == true;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Lists explicitly user-flagged or disliked responses via `GET /api/v1/admin/feedback`.
  Future<List<AdminFeedbackItem>> listFeedback({
    bool onlyOpen = false,
    int limit = 50,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final uri = Uri.parse('$_baseUrl/api/v1/admin/feedback').replace(
        queryParameters: <String, String>{
          'only_open': onlyOpen ? 'true' : 'false',
          'limit': '$limit',
        },
      );
      final req = await client.getUrl(uri).timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      final list = decoded is Map<String, dynamic> ? decoded['items'] : null;
      if (list is! List) return const <AdminFeedbackItem>[];
      return list
          .whereType<Map<String, dynamic>>()
          .map(AdminFeedbackItem.fromJson)
          .toList(growable: false);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Resolves or reopens a flagged feedback item via `PATCH /api/v1/admin/feedback/{id}`.
  Future<AdminFeedbackItem> resolveFeedback({
    required int id,
    required bool resolved,
    String note = '',
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final req = await client
          .patchUrl(Uri.parse('$_baseUrl/api/v1/admin/feedback/$id'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode(jsonEncode(<String, dynamic>{
        'resolved': resolved,
        'resolution_note': note,
      })));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected feedback response.');
      }
      return AdminFeedbackItem.fromJson(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Revokes all active Firebase refresh tokens for [uid] when Firebase Admin SDK is active.
  Future<bool> revokeUserSessions(
    String uid, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
    try {
      final encoded = Uri.encodeComponent(uid);
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/admin/users/$encoded/revoke'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode('{}'));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded['revoked'] == true;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  static String _extractError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> && decoded['detail'] != null) {
        return 'HTTP $statusCode: ${decoded['detail']}';
      }
    } catch (_) {
      // Fallback to status code.
    }
    return 'Request failed with HTTP $statusCode';
  }
}
