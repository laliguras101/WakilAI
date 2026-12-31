import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../services/admin_backend_service.dart';
import '../../services/app_update_service.dart';
import '../../services/backend_discovery.dart';
import '../../services/gemini_live_service.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';
import '../widgets/app_update_dialog.dart';
import 'admin_user_detail_screen.dart';

class _AdminEventEntry {
  final String code;
  final String title;
  final String timestamp;
  final bool isAlert;

  const _AdminEventEntry({
    required this.code,
    required this.title,
    required this.timestamp,
    required this.isAlert,
  });
}

/// US-14 / US-53 / US-54: Admin Console Workspace Screen (Swiss / Gemini Light Monochrome)
class AdminWorkspaceScreen extends StatefulWidget {
  final String userEmail;
  final VoidCallback onSignOut;
  final VoidCallback? onSwitchToChat;
  final AdminBackendService? backendService;
  final Future<LiveAttachment?> Function({List<String>? mimeTypes})? filePicker;
  final Future<List<BackendNodeStatus>> Function()? serverNodesProber;

  const AdminWorkspaceScreen({
    super.key,
    required this.userEmail,
    required this.onSignOut,
    this.onSwitchToChat,
    this.backendService,
    this.filePicker,
    this.serverNodesProber,
  });

  @override
  State<AdminWorkspaceScreen> createState() => _AdminWorkspaceScreenState();
}

class _AdminWorkspaceScreenState extends State<AdminWorkspaceScreen> {
  int _selectedNavIndex = 0;
  int _selectedDayIndex = 4; // Friday peak
  bool _isQdrantSynced = false;
  bool _isLoadingTelemetry = false;
  bool _isReindexing = false;
  bool _isUploadingFile = false;
  String? _telemetryError;
  AdminTelemetrySnapshot? _telemetry;
  AdminMetrics? _metrics;
  AdminRuntimeConfig _config = const AdminRuntimeConfig();
  List<AdminAuditEvent> _auditEvents = const <AdminAuditEvent>[];
  List<AdminObservedUser> _users = const <AdminObservedUser>[];
  List<AdminFeedbackItem> _feedbackItems = const <AdminFeedbackItem>[];
  Map<String, dynamic> _sttPool = const <String, dynamic>{};
  bool _firebaseAdminSdkConfigured = false;
  String _firebaseAdminStatusNote = '';
  bool _firebaseStateSyncEnabled = false;
  String _firebaseStateSyncNote = '';
  String _userQuery = '';
  String _userStatusFilter = 'all';
  bool _isSavingConfig = false;
  bool _isPruningLogs = false;
  bool _isScanningServers = false;
  List<BackendNodeStatus> _serverNodes = const <BackendNodeStatus>[];
  final AppUpdateService _appUpdateService = AppUpdateService();
  AdminAppReleaseSnapshot? _adminRelease;
  bool _isLoadingRelease = false;
  List<AdminCorpusDocument> _corpusDocs = const <AdminCorpusDocument>[];
  String _corpusQuery = '';
  String _uploadCategory = 'CODES';
  final TextEditingController _actNameController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<_AdminEventEntry> _liveEvents = <_AdminEventEntry>[];
  AdminBackendService? _backendService;
  bool _useLiveBackend = false;

  static const List<String> _uploadCategories = <String>[
    'CODES',
    'NKP',
    'CONSTITUTION',
    'DIRECTIVES',
    'OTHER',
  ];

  static const List<int> _maxTokenOptions = <int>[512, 1024, 2048, 4096];
  static const List<int> _retentionOptions = <int>[7, 30, 90];

  static const List<({String shortDay, String fullDay, String value, double ratio})>
      _weeklyVolume = [
    (shortDay: 'M', fullDay: 'Monday', value: '6.2k', ratio: 0.59),
    (shortDay: 'T', fullDay: 'Tuesday', value: '7.1k', ratio: 0.68),
    (shortDay: 'W', fullDay: 'Wednesday', value: '8.0k', ratio: 0.77),
    (shortDay: 'T', fullDay: 'Thursday', value: '7.8k', ratio: 0.75),
    (shortDay: 'F', fullDay: 'Friday', value: '10.4k', ratio: 1.00),
    (shortDay: 'S', fullDay: 'Saturday', value: '8.4k', ratio: 0.81),
    (shortDay: 'S', fullDay: 'Sunday', value: '6.3k', ratio: 0.61),
  ];

  static const List<({IconData icon, String label})> _navItems = [
    (icon: Icons.bar_chart_rounded, label: 'Overview'),
    (icon: Icons.menu_book_outlined, label: 'Corpus'),
    (icon: Icons.people_outline, label: 'Users'),
    (icon: Icons.tune, label: 'Audit & Config'),
  ];

  void _onDiscoveryStateChanged() {
    if (!mounted) return;
    setState(() {
      if (BackendDiscovery.lastProbeResults.isNotEmpty) {
        _serverNodes = BackendDiscovery.lastProbeResults;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    BackendDiscovery.stateVersion.addListener(_onDiscoveryStateChanged);
    final isWidgetTestBinding = WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
    _useLiveBackend = widget.backendService != null || !isWidgetTestBinding;
    if (_useLiveBackend) {
      _backendService = widget.backendService ?? AdminBackendService();
      unawaited(_refreshLiveData());
      if (widget.backendService == null || widget.serverNodesProber != null) {
        unawaited(_scanServers(autoSelectBest: BackendDiscovery.isAutoMode));
      }
      if (widget.backendService == null) {
        unawaited(_loadAdminRelease());
      }
    }
  }

  @override
  void dispose() {
    BackendDiscovery.stateVersion.removeListener(_onDiscoveryStateChanged);
    _actNameController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _formatInt(int value) {
    final s = value.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) {
        buf.write(',');
      }
      buf.write(s[i]);
    }
    return buf.toString();
  }

  String _shortModelName(String model) {
    final idx = model.lastIndexOf('/');
    return idx >= 0 && idx < model.length - 1 ? model.substring(idx + 1) : model;
  }

  void _recordEvent({
    required String code,
    required String title,
    required bool isAlert,
  }) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    _liveEvents.insert(
      0,
      _AdminEventEntry(
        code: code,
        title: title,
        timestamp: '$hh:$mm:$ss',
        isAlert: isAlert,
      ),
    );
    if (_liveEvents.length > 30) {
      _liveEvents.removeRange(30, _liveEvents.length);
    }
  }

  void _showToast(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: const TextStyle(color: AppColors.surfacePure, fontSize: 13),
          ),
          backgroundColor: AppColors.primaryBlack,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<void> _refreshLiveData() async {
    final service = _backendService;
    if (service == null || !mounted) return;
    setState(() {
      _isLoadingTelemetry = true;
      _telemetryError = null;
    });
    try {
      final data = await service.fetchAdminDashboard();
      if (!mounted) return;
      final snap = data.health;
      setState(() {
        _telemetry = snap;
        _metrics = data.metrics;
        _config = data.config;
        _auditEvents = data.recentEvents;
        _sttPool = data.sttPool;
        _firebaseAdminSdkConfigured = data.firebaseAdminSdkConfigured;
        _firebaseAdminStatusNote = data.firebaseAdminStatusNote;
        _firebaseStateSyncEnabled = data.firebaseStateSyncEnabled;
        _firebaseStateSyncNote = data.firebaseStateSyncNote;
        _isQdrantSynced = snap.isIndexSynced;
        _telemetryError = null;
        if (data.metrics.weeklyVolume.isNotEmpty) {
          _selectedDayIndex = data.metrics.weeklyVolume.length - 1;
        }
        _liveEvents
          ..clear()
          ..addAll(
            data.recentEvents.map(
              (ev) => _AdminEventEntry(
                code: ev.code,
                title: ev.actorEmail.isNotEmpty
                    ? '${ev.title} (${ev.actorEmail})'
                    : ev.title,
                timestamp: _formatShortTimestamp(ev.tsIso),
                isAlert: ev.isAlert,
              ),
            ),
          );
      });
      await Future.wait(<Future<void>>[
        _loadCorpusQuietly(service),
        _loadUsersQuietly(service),
        _loadFeedbackQuietly(service),
      ]);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _telemetryError = err.toString();
      });
      _recordEvent(
        code: 'ERR',
        title: 'Admin telemetry fetch failed: $err',
        isAlert: true,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingTelemetry = false;
        });
      }
    }
  }

  Future<void> _loadFeedbackQuietly(AdminBackendService service) async {
    try {
      final items = await service.listFeedback(onlyOpen: false, limit: 30);
      if (!mounted) return;
      setState(() {
        _feedbackItems = items;
      });
    } catch (_) {
      // Optional queue; do not block telemetry overview.
    }
  }

  Future<void> _resolveFeedbackItem(AdminFeedbackItem item) async {
    final service = _backendService;
    if (service == null) return;
    try {
      await service.resolveFeedback(
        id: item.id,
        resolved: !item.resolved,
        note: !item.resolved ? 'Reviewed in Admin Console' : '',
      );
      await _loadFeedbackQuietly(service);
      _showToast(!item.resolved ? 'Marked resolved' : 'Reopened item');
    } catch (err) {
      _showToast('Feedback update failed: $err');
    }
  }

  Future<void> _revokeUserSessions(AdminObservedUser user) async {
    final service = _backendService;
    if (service == null) return;
    try {
      await service.revokeUserSessions(user.uid);
      _showToast('Revoked sessions for ${user.email.isNotEmpty ? user.email : user.uid}');
    } catch (err) {
      _showToast('Revoke failed: $err');
    }
  }

  String _formatBreakdown(Map<String, int> map) {
    if (map.isEmpty) return '—';
    return map.entries.take(4).map((e) => '${e.key}: ${e.value}').join(' • ');
  }

  Future<void> _loadCorpusQuietly(AdminBackendService service) async {
    try {
      final docs = await service.listCorpus();
      if (!mounted) return;
      setState(() {
        _corpusDocs = docs;
      });
    } catch (corpusErr) {
      _recordEvent(
        code: 'WARN',
        title: 'Corpus listing unavailable: $corpusErr',
        isAlert: true,
      );
    }
  }

  Future<void> _loadUsersQuietly(AdminBackendService service) async {
    try {
      final users = await service.listUsers(
        query: _userQuery,
        status: _userStatusFilter,
      );
      if (!mounted) return;
      setState(() {
        _users = users;
      });
    } catch (usersErr) {
      _recordEvent(
        code: 'WARN',
        title: 'Users listing unavailable: $usersErr',
        isAlert: true,
      );
    }
  }

  String _formatShortTimestamp(String iso) {
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return iso;
    final local = parsed.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '${local.month}/${local.day} $hh:$mm';
  }

  Future<void> _openUserDetail(AdminObservedUser user) async {
    final service = _backendService;
    if (service == null || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AdminUserDetailScreen(
          initialUser: user,
          backendService: service,
          adminEmail: widget.userEmail,
          onToggleSuspend: _toggleUserSuspension,
          onRevokeSessions: _revokeUserSessions,
          onUpdateNote: (target, note) async {
            await service.updateUser(target.uid, note: note);
            await _loadUsersQuietly(service);
          },
        ),
      ),
    );
    if (!mounted) return;
    await _refreshLiveData();
  }

  Future<void> _toggleUserSuspension(AdminObservedUser user) async {
    final service = _backendService;
    if (service == null || user.isAdmin) return;
    try {
      await service.updateUser(user.uid, suspended: !user.suspended);
      _showToast(
        user.suspended
            ? 'Reactivated ${user.email}.'
            : 'Suspended ${user.email}.',
      );
      await _refreshLiveData();
    } catch (err) {
      _showToast('User update failed: $err');
    }
  }

  Future<void> _saveRuntimeConfig() async {
    final service = _backendService;
    if (service == null || _isSavingConfig) return;
    setState(() => _isSavingConfig = true);
    try {
      final updated = await service.updateConfig(_config.toJson());
      if (!mounted) return;
      setState(() => _config = updated);
      _showToast('Runtime configuration saved.');
      await _refreshLiveData();
    } catch (err) {
      _showToast('Config save failed: $err');
    } finally {
      if (mounted) setState(() => _isSavingConfig = false);
    }
  }

  Future<void> _pruneOldLogs() async {
    final service = _backendService;
    if (service == null || _isPruningLogs) return;
    setState(() => _isPruningLogs = true);
    try {
      final res = await service.pruneLogs();
      final apiDel = res['deleted_api_events'] ?? 0;
      final auditDel = res['deleted_audit_events'] ?? 0;
      _showToast('Pruned $apiDel API events & $auditDel audit rows.');
      await _refreshLiveData();
    } catch (err) {
      _showToast('Log prune failed: $err');
    } finally {
      if (mounted) setState(() => _isPruningLogs = false);
    }
  }

  Future<void> _triggerIndexSync() async {
    final service = _backendService;
    if (!_useLiveBackend || service == null) {
      setState(() {
        _isQdrantSynced = true;
      });
      _showToast('Qdrant Vector DB index synchronized with 128k legal embeddings.');
      return;
    }
    if (_isReindexing) return;
    setState(() {
      _isReindexing = true;
    });
    try {
      final res = await service.reindexCorpus();
      _recordEvent(
        code: res.isSuccess ? 'SYNC' : 'ERR',
        title: res.message.isNotEmpty
            ? res.message
            : 'Re-index ${res.status}: ${_formatInt(res.chunksIndexed)} chunks indexed',
        isAlert: !res.isSuccess,
      );
      _showToast(
        res.message.isNotEmpty
            ? res.message
            : 'Corpus re-indexed (${_formatInt(res.chunksIndexed)} chunks).',
      );
      await _refreshLiveData();
    } catch (err) {
      _recordEvent(
        code: 'ERR',
        title: 'Re-index failed: $err',
        isAlert: true,
      );
      _showToast('Re-index failed: $err');
    } finally {
      if (mounted) {
        setState(() {
          _isReindexing = false;
        });
      }
    }
  }

  Future<void> _pickAndUploadDocument() async {
    final service = _backendService;
    if (!_useLiveBackend || service == null || _isUploadingFile) return;

    final picker = widget.filePicker ?? GeminiLiveService.pickFile;
    final attachment = await picker(
      mimeTypes: const <String>[
        'application/pdf',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'text/plain',
        'text/markdown',
        'text/html',
        'application/json',
      ],
    );
    if (attachment == null) {
      return;
    }
    final bytes = base64Decode(attachment.base64Data);
    if (bytes.isEmpty) {
      _showToast('Selected file is empty.');
      return;
    }
    setState(() {
      _isUploadingFile = true;
    });
    try {
      final res = await service.uploadCorpusFile(
        fileName: attachment.name,
        bytes: bytes,
        category: _uploadCategory,
        actName: _actNameController.text.trim().isEmpty
            ? null
            : _actNameController.text.trim(),
      );
      _recordEvent(
        code: res.isSuccess ? 'INGEST' : 'ERR',
        title: res.message.isNotEmpty
            ? res.message
            : 'Uploaded ${attachment.name}: ${_formatInt(res.chunksIndexed)} chunks',
        isAlert: !res.isSuccess,
      );
      _showToast(
        res.deduplicated
            ? '${attachment.name} already indexed (duplicate skipped).'
            : 'Indexed ${attachment.name} (${_formatInt(res.chunksIndexed)} chunks).',
      );
      _actNameController.clear();
      await _refreshLiveData();
    } catch (err) {
      _recordEvent(
        code: 'ERR',
        title: 'Upload failed (${attachment.name}): $err',
        isAlert: true,
      );
      _showToast('Upload failed: $err');
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingFile = false;
        });
      }
    }
  }

  Future<void> _deleteCorpusDoc(AdminCorpusDocument doc) async {
    final service = _backendService;
    if (service == null) return;
    try {
      final deleted = await service.deleteCorpusDocument(doc.docId);
      if (deleted) {
        _recordEvent(
          code: 'DEL',
          title: 'Deleted ${doc.title} (${doc.docId})',
          isAlert: false,
        );
        _showToast('Removed ${doc.title} from corpus.');
        await _refreshLiveData();
      }
    } catch (err) {
      _recordEvent(
        code: 'ERR',
        title: 'Delete failed (${doc.title}): $err',
        isAlert: true,
      );
      _showToast('Delete failed: $err');
    }
  }

  void _showIngestionLogsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfacePure,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
      ),
      builder: (sheetContext) {
        final maxSheetHeight = MediaQuery.of(sheetContext).size.height * 0.85;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.outlineVariant.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(9999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Ingestion & Error Logs',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                      letterSpacing: -0.45,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Recent statutory pipeline & vector sync events',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_liveEvents.isNotEmpty) ...[
                    for (int i = 0; i < _liveEvents.length; i++) ...[
                      _buildLogEntry(
                        code: _liveEvents[i].code,
                        title: _liveEvents[i].title,
                        timestamp: _liveEvents[i].timestamp,
                        isAlert: _liveEvents[i].isAlert,
                      ),
                      if (i < _liveEvents.length - 1) const SizedBox(height: 8),
                    ],
                  ] else ...[
                    _buildLogEntry(
                      code: 'SYNC',
                      title: 'BM25 Hybrid Corpus refreshed (48 Nepal Acts)',
                      timestamp: '12m ago',
                      isAlert: false,
                    ),
                    const SizedBox(height: 8),
                    _buildLogEntry(
                      code: _isQdrantSynced ? 'SYNC' : 'WARN',
                      title: _isQdrantSynced
                          ? 'Qdrant Vector DB delta embeddings verified'
                          : 'Qdrant Vector DB awaiting scheduled delta re-index',
                      timestamp: _isQdrantSynced ? 'Just now' : '18m ago',
                      isAlert: !_isQdrantSynced,
                    ),
                    const SizedBox(height: 8),
                    _buildLogEntry(
                      code: 'OK',
                      title: 'Gemini 1.5 Pro health probe passed (280ms)',
                      timestamp: '25m ago',
                      isAlert: false,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLogEntry({
    required String code,
    required String title,
    required String timestamp,
    required bool isAlert,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isAlert ? AppColors.errorContainer : AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: isAlert
                  ? AppColors.crimsonError
                  : AppColors.primaryBlack,
              borderRadius: BorderRadius.circular(9999),
            ),
            child: Text(
              code,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: AppColors.surfacePure,
                letterSpacing: 0.44,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: isAlert
                        ? AppColors.onErrorContainer
                        : AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  timestamp,
                  style: TextStyle(
                    fontSize: 11,
                    color: isAlert
                        ? AppColors.onErrorContainer
                        : AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('admin_workspace_screen'),
      backgroundColor: AppColors.surfacePure,
      body: SafeArea(
        child: Column(
          children: [
            _buildFrostedHeader(),
            Expanded(
              child: AuroraBackground(
                child: SingleChildScrollView(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: FadeSlideIn(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildConsoleIdentityCard(),
                            const SizedBox(height: 16),
                            if (_selectedNavIndex == 0) ...[
                              _buildSystemHealthBanner(),
                              const SizedBox(height: 16),
                              _buildServerSelectorCard(),
                              const SizedBox(height: 16),
                              _buildAppReleaseCard(),
                              const SizedBox(height: 16),
                              _buildKpiGrid(),
                              const SizedBox(height: 16),
                              _buildQueryVolumeCard(),
                              const SizedBox(height: 16),
                              _buildRagServicesSection(),
                              const SizedBox(height: 16),
                              _buildQuickActions(),
                            ] else ...[
                              _buildSecondaryTabView(_selectedNavIndex),
                            ],
                            const SizedBox(height: 20),
                            const Text(
                              'Made by theWrongBrothers',
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textMuted,
                                letterSpacing: 0.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _buildFrostedBottomNav(),
          ],
        ),
      ),
    );
  }

  Widget _buildFrostedHeader() {
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          decoration: BoxDecoration(
            color: AppColors.surfacePure.withValues(alpha: 0.86),
            border: const Border(
              bottom: BorderSide(color: AppColors.hairline),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    const SizedBox(
                      width: 30,
                      child: WakilLogo(size: 30),
                    ),
                    const SizedBox(width: 10),
                    const Flexible(
                      child: Text(
                        'Wakil Admin',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                          letterSpacing: -0.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.accentSoft,
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(
                          color: AppColors.accent.withValues(alpha: 0.18),
                        ),
                      ),
                      child: const Text(
                        'ADMIN',
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 14 / 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.accentDeep,
                          letterSpacing: 0.55,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.onSwitchToChat != null) ...[
                const SizedBox(width: 8),
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceLow,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: IconButton(
                    key: const Key('admin_switch_to_chat_button'),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 16,
                      color: AppColors.textPrimary,
                    ),
                    onPressed: widget.onSwitchToChat,
                    tooltip: 'Citizen Chat',
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  gradient: AppColors.brandGradient,
                  shape: BoxShape.circle,
                  boxShadow: AppColors.softShadow(
                    alpha: 0.18,
                    blur: 14,
                    y: 6,
                  ),
                ),
                child: IconButton(
                  key: const Key('admin_sign_out_button'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 34,
                    height: 34,
                  ),
                  icon: const Icon(
                    Icons.logout,
                    size: 15,
                    color: AppColors.surfacePure,
                  ),
                  onPressed: widget.onSignOut,
                  tooltip: 'Sign Out',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConsoleIdentityCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.surfacePure.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.hairline),
        boxShadow: AppColors.softShadow(alpha: 0.06, blur: 22, y: 8),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: AppColors.accentGradient,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppColors.accentShadow(alpha: 0.24),
            ),
            child: const Icon(
              Icons.admin_panel_settings_outlined,
              size: 21,
              color: AppColors.surfacePure,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Admin Console Workspace',
                  key: Key('admin_console_title'),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accentSoft,
                    borderRadius: BorderRadius.circular(9999),
                  ),
                  child: Text(
                    'Role: System Administrator (${widget.userEmail})',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accentDeep,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _scanServers({bool autoSelectBest = false}) async {
    if (_isScanningServers) return;
    setState(() => _isScanningServers = true);
    try {
      final results = await (widget.serverNodesProber != null
          ? widget.serverNodesProber!()
          : BackendDiscovery.probeAllNodes(
              timeout: BackendDiscovery.defaultRemoteTimeout,
            ));
      if (!mounted) return;
      String? switchedTo;
      final hasHealthy = results.any((n) => n.healthy);
      if (autoSelectBest && BackendDiscovery.isAutoMode) {
        final best = results.where((n) => n.healthy).firstOrNull;
        if (best != null && best.url != BackendDiscovery.active) {
          await BackendDiscovery.setAutoMode(reprobe: false);
          switchedTo = best.url;
        }
      }
      if (!mounted) return;
      setState(() {
        _serverNodes = results;
      });
      if (switchedTo != null) {
        _showToast('Auto-switched to fastest server: ${BackendDiscovery.nodeLabel(switchedTo)}');
        unawaited(_refreshLiveData());
      } else if (hasHealthy && (_telemetry == null || _telemetryError != null)) {
        // Recover banner/metrics immediately if a healthy server was found while UI showed Offline/Connecting.
        unawaited(_refreshLiveData());
      }
    } finally {
      if (mounted) {
        setState(() => _isScanningServers = false);
      }
    }
  }

  Future<void> _enableAutoServerMode() async {
    setState(() => _isScanningServers = true);
    try {
      final best = await BackendDiscovery.setAutoMode();
      if (!mounted) return;
      setState(() {
        _serverNodes = BackendDiscovery.lastProbeResults;
      });
      if (best != null) {
        _showToast('Auto mode: using ${BackendDiscovery.nodeLabel(best)}');
        await _refreshLiveData();
      } else {
        _showToast('Auto mode enabled (no servers reachable right now)');
      }
    } finally {
      if (mounted) setState(() => _isScanningServers = false);
    }
  }

  Future<void> _selectManualServer(String url) async {
    final chosen = await BackendDiscovery.setManualServer(url);
    if (!mounted) return;
    setState(() {});
    _showToast('Switched to ${BackendDiscovery.nodeLabel(chosen)}');
    await _refreshLiveData();
  }

  Future<void> _showAddCustomServerDialog() async {
    final ctrl = TextEditingController(text: 'https://');
    final added = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfacePure,
        title: const Text(
          'Add Server URL',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'https://node.tailnet.ts.net',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primaryBlack,
              foregroundColor: AppColors.surfacePure,
            ),
            child: const Text('Probe & Add'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (added == null || added.isEmpty) return;
    final saved = await BackendDiscovery.addCustomServer(added);
    if (saved == null) {
      _showToast('Enter a valid http:// or https:// server URL');
      return;
    }
    await _scanServers();
    if (!mounted) return;
    await _selectManualServer(saved);
  }

  Future<void> _loadAdminRelease() async {
    if (_isLoadingRelease) return;
    setState(() => _isLoadingRelease = true);
    try {
      final snap = await _appUpdateService.fetchAdminRelease();
      if (!mounted) return;
      setState(() => _adminRelease = snap);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingRelease = false);
    }
  }

  Future<void> _checkDeviceUpdateFromAdmin() async {
    try {
      final info = await _appUpdateService.checkForUpdate();
      if (!mounted) return;
      if (info == null) {
        _showToast('This device is already on the latest version.');
        return;
      }
      await showAppUpdateDialog(context, info, service: _appUpdateService);
    } catch (_) {
      if (!mounted) return;
      _showToast('Could not check for app updates right now.');
    }
  }

  Future<void> _showPublishReleaseDialog() async {
    final current = _adminRelease?.release;
    final verNameCtrl = TextEditingController(
      text: (current?['version_name'] ?? '').toString(),
    );
    final verCodeCtrl = TextEditingController(
      text: (current?['version_code'] ?? '').toString(),
    );
    final urlCtrl = TextEditingController(
      text: (current?['external_download_url'] ?? current?['download_url'] ?? '')
          .toString(),
    );
    final shaCtrl = TextEditingController(
      text: (current?['sha256'] ?? '').toString(),
    );
    final notesCtrl = TextEditingController(
      text: (current?['release_notes'] ?? '').toString(),
    );
    bool mandatory = current?['mandatory'] == true;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppColors.surfacePure,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: AppColors.hairline),
          ),
          title: const Text(
            'Publish App Release',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: verNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Version name (e.g. 1.0.13)',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: verCodeCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Version code (e.g. 14)',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'HTTPS APK URL or /api/v1/app/download/...',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: shaCtrl,
                  decoration: const InputDecoration(
                    labelText: 'SHA-256 hex (optional)',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: notesCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Release notes',
                  ),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Mandatory update',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: mandatory,
                  onChanged: (v) => setLocal(() => mandatory = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primaryBlack,
                foregroundColor: AppColors.surfacePure,
              ),
              child: const Text('Publish'),
            ),
          ],
        ),
      ),
    );
    final vName = verNameCtrl.text.trim();
    final vCode = int.tryParse(verCodeCtrl.text.trim()) ?? 0;
    final dlUrl = urlCtrl.text.trim();
    final sha = shaCtrl.text.trim();
    final notes = notesCtrl.text.trim();
    verNameCtrl.dispose();
    verCodeCtrl.dispose();
    urlCtrl.dispose();
    shaCtrl.dispose();
    notesCtrl.dispose();
    if (saved != true) return;
    if (vName.isEmpty || vCode < 1 || dlUrl.isEmpty) {
      _showToast('Enter version name, version code, and APK URL.');
      return;
    }
    try {
      await _appUpdateService.publishAdminReleaseMetadata(
        versionName: vName,
        versionCode: vCode,
        releaseNotes: notes,
        mandatory: mandatory,
        downloadUrl: dlUrl,
        sha256: sha,
      );
      if (!mounted) return;
      _showToast('Published Wakil v$vName ($vCode).');
      await _loadAdminRelease();
    } catch (e) {
      if (!mounted) return;
      _showToast(
        e.toString().replaceFirst('Bad state: ', '').trim(),
      );
    }
  }

  Widget _buildAppReleaseCard() {
    final snap = _adminRelease;
    final rel = snap?.release;
    final sha = (rel?['sha256'] ?? '').toString().trim();
    final sizeBytes = (rel?['size_bytes'] as num?)?.toInt() ?? 0;
    final sizeMb =
        sizeBytes > 0 ? '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB' : '';
    final hosted = snap?.localFileReady == true;
    final hasRelease = rel != null;

    return Container(
      key: const Key('admin_app_release_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.system_update_rounded,
                size: 18,
                color: AppColors.textPrimary,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'App Release (In-App Updates)',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Refresh release info',
                visualDensity: VisualDensity.compact,
                icon: _isLoadingRelease
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primaryBlack,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                onPressed: _isLoadingRelease
                    ? null
                    : () => unawaited(_loadAdminRelease()),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            hasRelease
                ? 'Latest: ${snap!.versionLabel}'
                    '${sizeMb.isNotEmpty ? ' • $sizeMb' : ''}'
                    ' • ${hosted ? 'Hosted on backend' : 'External HTTPS'}'
                : 'No APK release published yet. Run scripts/publish_app_update.ps1 or tap Set Release.',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textMuted,
              height: 1.35,
            ),
          ),
          if (sha.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'SHA-256: ${sha.length > 16 ? '${sha.substring(0, 16)}…' : sha}',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textMuted,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => unawaited(_showPublishReleaseDialog()),
                icon: const Icon(Icons.publish_rounded, size: 16),
                label: const Text('Set Release'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primaryBlack,
                  side: const BorderSide(color: AppColors.hairline),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9999),
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(_checkDeviceUpdateFromAdmin()),
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('Check Device'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primaryBlack,
                  side: const BorderSide(color: AppColors.hairline),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9999),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildServerSelectorCard() {
    final isAuto = BackendDiscovery.isAutoMode;
    final activeUrl = BackendDiscovery.bestImmediateUrl();
    final nodes = _serverNodes.isNotEmpty
        ? _serverNodes
        : BackendDiscovery.lastProbeResults;
    final onlineCount = nodes.where((n) => n.healthy).length;
    final corpusVersions = nodes
        .where((n) => n.healthy && n.corpusVersion.trim().isNotEmpty)
        .map((n) => n.corpusVersion.trim())
        .toSet();
    final hasCorpusDrift = corpusVersions.length > 1;
    final syncOn = _firebaseStateSyncEnabled || (_metrics?.clusterSynced ?? false);

    return Container(
      key: const Key('admin_server_selector_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.dns_outlined, size: 18, color: AppColors.textPrimary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Backend Server',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isAuto ? AppColors.accentSoft : AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Text(
                  isAuto ? 'AUTO' : 'MANUAL',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: isAuto ? AppColors.accentDeep : AppColors.textPrimary,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                key: const Key('admin_server_scan_button'),
                tooltip: 'Scan running servers & latency',
                visualDensity: VisualDensity.compact,
                icon: _isScanningServers
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primaryBlack,
                        ),
                      )
                    : const Icon(Icons.radar_rounded, size: 18),
                onPressed: _isScanningServers
                    ? null
                    : () => unawaited(_scanServers(autoSelectBest: isAuto)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              Tooltip(
                message: _firebaseStateSyncNote.isNotEmpty
                    ? _firebaseStateSyncNote
                    : (syncOn
                        ? 'Operational state synced across servers via Firestore'
                        : 'Mount FIREBASE_SERVICE_ACCOUNT_PATH to sync state across servers'),
                child: Container(
                  key: const Key('admin_firebase_sync_pill'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: syncOn
                        ? const Color(0xFFDCFCE7)
                        : AppColors.surfaceLow,
                    borderRadius: BorderRadius.circular(9999),
                    border: Border.all(
                      color: syncOn
                          ? const Color(0xFF15803D).withValues(alpha: 0.35)
                          : AppColors.hairline,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        syncOn ? Icons.cloud_done_outlined : Icons.storage_outlined,
                        size: 12,
                        color: syncOn
                            ? const Color(0xFF15803D)
                            : AppColors.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        syncOn ? 'Firebase Sync: ON' : 'SQLite-only',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: syncOn
                              ? const Color(0xFF15803D)
                              : AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (hasCorpusDrift)
                Container(
                  key: const Key('admin_corpus_drift_badge'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(9999),
                    border: Border.all(
                      color: const Color(0xFFD97706).withValues(alpha: 0.45),
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 12,
                        color: Color(0xFFB45309),
                      ),
                      SizedBox(width: 4),
                      Text(
                        'CORPUS DRIFT',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFB45309),
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (hasCorpusDrift) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                'Healthy servers report different corpus fingerprints (${corpusVersions.join(' vs ')}). Run sync_corpus_snapshot to align indexes.',
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF92400E),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('admin_server_auto_mode_button'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: _isScanningServers ? null : () => unawaited(_enableAutoServerMode()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                    decoration: BoxDecoration(
                      color: isAuto ? AppColors.primaryBlack : AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      'Auto (Best Latency)',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isAuto ? AppColors.surfacePure : AppColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('admin_server_add_button'),
                onPressed: _showAddCustomServerDialog,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.hairline),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add URL', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (nodes.isEmpty)
            Text(
              _isScanningServers
                  ? 'Scanning servers and measuring latency…'
                  : 'Tap scan to detect live servers and latency. Active: ${BackendDiscovery.nodeLabel(activeUrl)}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            )
          else ...[
            Text(
              '$onlineCount of ${nodes.length} running • Equal priority • EWMA latency + circuit breaker',
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
            const SizedBox(height: 8),
            for (final node in nodes) ...[
              InkWell(
                key: Key('admin_server_node_${node.url}'),
                borderRadius: BorderRadius.circular(14),
                onTap: () => unawaited(_selectManualServer(node.url)),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: node.url == activeUrl
                        ? AppColors.accentSoft.withValues(alpha: 0.65)
                        : AppColors.surfaceLow,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: node.url == activeUrl
                          ? AppColors.accent
                          : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: node.healthy
                              ? const Color(0xFF15803D)
                              : AppColors.crimsonError,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    node.label,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                ),
                                if (node.url == activeUrl) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.primaryBlack,
                                      borderRadius: BorderRadius.circular(9999),
                                    ),
                                    child: const Text(
                                      'ACTIVE',
                                      style: TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.surfacePure,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              <String>[
                                node.url.replaceFirst(RegExp(r'^https?://'), ''),
                                if (node.qdrantPoints != null)
                                  '${_formatInt(node.qdrantPoints!)} pts',
                                if (node.corpusVersion.trim().isNotEmpty)
                                  'v:${node.corpusVersion.trim()}',
                                if (node.healthy &&
                                    node.ewmaLatencyMs != null &&
                                    node.latencyMs != null &&
                                    (node.ewmaLatencyMs! - node.latencyMs!).abs() >= 20)
                                  'avg ${node.ewmaLatencyMs} ms',
                                if (node.circuitState == BackendCircuitState.halfOpen)
                                  'Canary probe ready',
                                if (node.circuitState == BackendCircuitState.open)
                                  node.explicitOfflinePoll
                                      ? 'Shutdown poll • retry in ${node.retryInSeconds()}s'
                                      : 'Circuit open (${node.consecutiveFailures}x) • retry in ${node.retryInSeconds()}s',
                              ].join(' • '),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surfacePure,
                          borderRadius: BorderRadius.circular(9999),
                          border: Border.all(color: AppColors.hairline),
                        ),
                        child: Text(
                          node.healthy
                              ? '${node.latencyMs ?? 0} ms'
                              : node.circuitState == BackendCircuitState.halfOpen
                                  ? 'Probing'
                                  : node.circuitState == BackendCircuitState.open
                                      ? (node.retryInSeconds() > 0
                                          ? 'Retry ${node.retryInSeconds()}s'
                                          : 'Retry now')
                                      : 'Offline',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: node.healthy
                                ? AppColors.textPrimary
                                : node.circuitState == BackendCircuitState.halfOpen
                                    ? const Color(0xFFB45309)
                                    : AppColors.crimsonError,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildSystemHealthBanner() {
    final snap = _telemetry;
    final maintenance = _useLiveBackend && _config.maintenanceMode;
    final bannerLabel = maintenance
        ? 'Maintenance Mode ON'
        : snap != null
            ? (snap.isOperational
                ? 'All Systems Operational'
                : 'RAG Backend Degraded')
            : (_telemetryError != null
                ? 'Backend Unreachable'
                : (_useLiveBackend ? 'Connecting to Backend…' : 'All Systems Operational'));
    final badgeLabel = snap != null
        ? 'qdrant: ${snap.qdrantMode}'
        : (_useLiveBackend ? 'live check' : 'ap-south-1 (KTM Edge)');
    final isAlert = maintenance ||
        (snap != null && !snap.isOperational) ||
        _telemetryError != null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: isAlert ? AppColors.errorContainer : AppColors.surfaceContainer,
        borderRadius: BorderRadius.circular(9999),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.05),
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: isAlert ? AppColors.crimsonError : AppColors.primaryBlack,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                bannerLabel,
                style: TextStyle(
                  fontSize: 11,
                  height: 14 / 11,
                  fontWeight: FontWeight.w600,
                  color: isAlert ? AppColors.onErrorContainer : AppColors.textPrimary,
                  letterSpacing: 0.44,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.surfaceHighest,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Text(
                  badgeLabel,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textOnVariant,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
              if (_useLiveBackend) ...[
                const SizedBox(width: 6),
                InkWell(
                  key: const Key('admin_refresh_telemetry_button'),
                  onTap: _isLoadingTelemetry ? null : _refreshLiveData,
                  borderRadius: BorderRadius.circular(9999),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: _isLoadingTelemetry
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.primaryBlack,
                            ),
                          )
                        : const Icon(
                            Icons.refresh_rounded,
                            size: 16,
                            color: AppColors.textPrimary,
                          ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKpiGrid() {
    final snap = _telemetry;
    final metrics = _metrics;
    if (snap != null) {
      final hasLiveTraffic = metrics != null && metrics.totalRequests > 0;
      return Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _buildKpiCard(
                    title: 'Qdrant Vectors',
                    icon: Icons.dns_outlined,
                    value: _formatInt(snap.qdrantPoints),
                    footerIcon: snap.qdrantConnected
                        ? Icons.check_circle_outline
                        : Icons.error_outline,
                    footerText: snap.qdrantConnected
                        ? '${snap.qdrantMode} • dim ${snap.embeddingDim}'
                        : 'Disconnected',
                    footerColor: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildKpiCard(
                    title: 'BM25 Chunks',
                    icon: Icons.bolt,
                    value: _formatInt(snap.bm25Docs),
                    footerIcon: Icons.menu_book_outlined,
                    footerText: '${_formatInt(snap.corpusDocuments)} indexed docs',
                    footerColor: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _buildKpiCard(
                    title: 'API Latency',
                    icon: Icons.speed,
                    value: hasLiveTraffic
                        ? '${metrics.avgLatencyMs}'
                        : '${snap.healthLatencyMs}',
                    unit: 'ms',
                    footerText: hasLiveTraffic
                        ? 'P95: ${metrics.p95LatencyMs}ms • ${metrics.dailyRequests} today'
                        : _shortModelName(snap.embeddingModel),
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildKpiCard(
                    title: hasLiveTraffic ? 'Observed Users' : 'LLM Providers',
                    icon: hasLiveTraffic ? Icons.group_outlined : Icons.hub_outlined,
                    value: hasLiveTraffic
                        ? _formatInt(metrics.totalUsers)
                        : '${snap.activeProvidersCount}/3',
                    footerText: hasLiveTraffic
                        ? '${metrics.activeUsers24h} active 24h • ${metrics.errorCount} errs'
                        : snap.llmDefaultModel,
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_useLiveBackend) {
      final placeholder = _telemetryError != null ? 'Offline' : '—';
      final sub = _telemetryError != null ? 'Tap refresh to retry' : 'Waiting for backend…';
      return Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _buildKpiCard(
                    title: 'Qdrant Vectors',
                    icon: Icons.dns_outlined,
                    value: placeholder,
                    footerText: sub,
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildKpiCard(
                    title: 'BM25 Chunks',
                    icon: Icons.bolt,
                    value: placeholder,
                    footerText: sub,
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _buildKpiCard(
                    title: 'API Latency',
                    icon: Icons.speed,
                    value: placeholder,
                    footerText: sub,
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildKpiCard(
                    title: 'Observed Users',
                    icon: Icons.group_outlined,
                    value: placeholder,
                    footerText: sub,
                    footerColor: AppColors.textOnVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildKpiCard(
                  title: 'Total Users',
                  icon: Icons.group_outlined,
                  value: '14,820',
                  footerIcon: Icons.arrow_upward,
                  footerText: '+12% this week',
                  footerColor: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildKpiCard(
                  title: 'Daily Queries',
                  icon: Icons.bolt,
                  value: '8,430',
                  footerIcon: Icons.trending_up,
                  footerText: '+18% vs yday',
                  footerColor: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildKpiCard(
                  title: 'Avg RAG Latency',
                  icon: Icons.speed,
                  value: '412',
                  unit: 'ms',
                  footerText: 'P95: 680ms • Fast',
                  footerColor: AppColors.textOnVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildKpiCard(
                  title: 'Flagged Query',
                  icon: Icons.flag_outlined,
                  value: '14',
                  footerText: '0.16% flag rate • Low',
                  footerColor: AppColors.textOnVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKpiCard({
    required String title,
    required IconData icon,
    required String value,
    String? unit,
    IconData? footerIcon,
    required String footerText,
    required Color footerColor,
  }) {
    return Container(
      constraints: const BoxConstraints(minHeight: 100),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(32),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.05),
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textOnVariant,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Icon(icon, size: 15, color: AppColors.textOnVariant),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: unit == null
                ? Text(
                    value,
                    style: const TextStyle(
                      fontSize: 24,
                      height: 30 / 24,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                      letterSpacing: -0.6,
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        value,
                        style: const TextStyle(
                          fontSize: 24,
                          height: 30 / 24,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                          letterSpacing: -0.6,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        unit,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 16 / 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textOnVariant,
                          letterSpacing: 0.13,
                        ),
                      ),
                    ],
                  ),
          ),
          Row(
            children: [
              if (footerIcon != null) ...[
                Icon(footerIcon, size: 11, color: footerColor),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  footerText,
                  style: TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: footerColor,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQueryVolumeCard() {
    final metrics = _metrics;
    final liveDays = (_useLiveBackend && metrics != null && metrics.weeklyVolume.isNotEmpty)
        ? metrics.weeklyVolume
        : null;
    final bars = liveDays != null
        ? liveDays
            .map(
              (d) => (
                shortDay: d.shortDay,
                fullDay: d.fullDay,
                value: _formatInt(d.count),
                ratio: d.count > 0 ? d.ratio.clamp(0.08, 1.0) : 0.04,
              ),
            )
            .toList(growable: false)
        : (_useLiveBackend
            ? const <({String shortDay, String fullDay, String value, double ratio})>[]
            : _weeklyVolume);
    if (bars.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceLow,
          borderRadius: BorderRadius.circular(32),
        ),
        child: Text(
          _telemetryError != null
              ? 'Query volume unavailable while backend is unreachable.'
              : 'Loading live 7-day query volume…',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
      );
    }
    final safeIdx = _selectedDayIndex.clamp(0, bars.length - 1);
    final selectedDay = bars[safeIdx];
    final totalText = liveDays != null
        ? _formatInt(metrics!.weeklyRequests)
        : '54,210';
    final peakText = liveDays != null
        ? (metrics!.weeklyRequests == 0
            ? 'No traffic yet'
            : '${selectedDay.fullDay}: ${selectedDay.value}')
        : (_selectedDayIndex == 4
            ? 'Peak: Friday'
            : '${selectedDay.fullDay}: ${selectedDay.value}');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(32),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.05),
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'QUERY VOLUME',
                      style: TextStyle(
                        fontSize: 11,
                        height: 14 / 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textOnVariant,
                        letterSpacing: 0.55,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          totalText,
                          style: const TextStyle(
                            fontSize: 18,
                            height: 24 / 18,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textPrimary,
                            letterSpacing: -0.18,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            liveDays != null
                                ? 'past 7 days (live SQLite)'
                                : 'past 7 days',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              height: 18 / 13,
                              fontWeight: FontWeight.w400,
                              color: AppColors.textOnVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceContainer,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Text(
                  peakText,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 120,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (int i = 0; i < bars.length; i++) ...[
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() {
                            _selectedDayIndex = i;
                          });
                        },
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Opacity(
                              opacity: safeIdx == i ? 1.0 : 0.0,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    bars[i].value,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      height: 14 / 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                      letterSpacing: 0.44,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Container(
                              height: 68 * bars[i].ratio,
                              width: double.infinity,
                              decoration: BoxDecoration(
                                color: safeIdx == i
                                    ? AppColors.primaryBlack
                                    : AppColors.surfaceHighest,
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(16),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                bars[i].shortDay,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 14 / 11,
                                  fontWeight: FontWeight.w600,
                                  color: safeIdx == i
                                      ? AppColors.textPrimary
                                      : AppColors.textOnVariant,
                                  letterSpacing: 0.44,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (i < bars.length - 1) const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRagServicesSection() {
    final snap = _telemetry;
    final llmTitle = snap?.llmDefaultModel ?? (_useLiveBackend ? 'LLM Gateway' : 'Gemini 1.5 Pro');
    final llmOk = snap == null ? !_useLiveBackend : snap.activeProvidersCount > 0;
    final llmLeft = snap != null
        ? 'Provider: ${snap.llmDefaultProvider}'
            '${snap.geminiKeyPoolSize > 0 ? ' • ${snap.geminiKeyPoolSize} keys' : ''}'
        : (_useLiveBackend ? 'Waiting for telemetry…' : 'Latency: 280ms');
    final llmRight = snap != null
        ? 'SearXNG: ${snap.searxngConfigured ? 'on' : 'off'} • Tavily: ${snap.tavilyConfigured ? 'on' : 'off'}'
        : (_useLiveBackend ? '—' : 'Quota: 62% remaining');
    final qdrantSynced = snap != null ? snap.isIndexSynced : _isQdrantSynced;
    final qdrantLeft = snap != null
        ? '${_formatInt(snap.qdrantPoints)} vectors'
        : (_useLiveBackend ? '—' : '128k embeddings');
    final qdrantRight = snap != null
        ? '${snap.qdrantMode} • dim ${snap.embeddingDim}'
        : (_useLiveBackend ? '—' : 'Mem: 2.1 GB / 8 GB');
    final bm25Left = snap != null
        ? '${_formatInt(snap.corpusDocuments)} indexed docs'
        : (_useLiveBackend ? '—' : '48 Nepal Acts & Codes');
    final bm25Right = snap != null
        ? '${_formatInt(snap.bm25Docs)} chunks'
        : (_useLiveBackend ? '—' : 'Synced 12m ago');
    final bm25Progress = snap == null
        ? 1.0
        : (snap.qdrantPoints > 0
            ? (snap.bm25Docs / snap.qdrantPoints).clamp(0.0, 1.0)
            : 0.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  'RAG Pipeline & Services',
                  style: TextStyle(
                    fontSize: 18,
                    height: 24 / 18,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.18,
                  ),
                ),
              ),
              SizedBox(width: 8),
              Text(
                '3 Active',
                style: TextStyle(
                  fontSize: 11,
                  height: 14 / 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textOnVariant,
                  letterSpacing: 0.44,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _buildServiceCard(
          icon: Icons.psychology_outlined,
          title: llmTitle,
          statusLabel: llmOk ? 'Operational' : 'Offline',
          leftMetric: llmLeft,
          rightMetric: llmRight,
          progress: llmOk ? 1.0 : 0.1,
          isWarningStatus: !llmOk,
        ),
        const SizedBox(height: 8),
        _buildServiceCard(
          icon: Icons.dns_outlined,
          title: 'Qdrant Vector DB',
          statusLabel: qdrantSynced ? 'Synced' : 'Sync Pending',
          leftMetric: qdrantLeft,
          rightMetric: qdrantRight,
          progress: qdrantSynced ? 1.0 : 0.26,
          isWarningStatus: !qdrantSynced,
        ),
        const SizedBox(height: 8),
        _buildServiceCard(
          icon: Icons.manage_search,
          title: 'BM25 Hybrid Corpus',
          statusLabel: (snap == null || snap.bm25Docs > 0) ? 'Synced' : 'Empty',
          leftMetric: bm25Left,
          rightMetric: bm25Right,
          progress: bm25Progress,
          isWarningStatus: snap != null && snap.bm25Docs == 0,
        ),
      ],
    );
  }

  Widget _buildServiceCard({
    required IconData icon,
    required String title,
    required String statusLabel,
    required String leftMetric,
    required String rightMetric,
    required double progress,
    required bool isWarningStatus,
  }) {
    final badgeBg =
        isWarningStatus ? AppColors.errorContainer : AppColors.surfaceHighest;
    final dotColor =
        isWarningStatus ? AppColors.crimsonError : AppColors.primaryBlack;
    final textColor =
        isWarningStatus ? AppColors.onErrorContainer : AppColors.textPrimary;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(32),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.05),
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: AppColors.textPrimary),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 16 / 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                          letterSpacing: 0.13,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 11,
                        height: 14 / 11,
                        fontWeight: FontWeight.w600,
                        color: textColor,
                        letterSpacing: 0.44,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  leftMetric,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w400,
                    color: AppColors.textOnVariant,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  rightMetric,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w400,
                    color: AppColors.textOnVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(9999),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 4,
              backgroundColor: AppColors.surfaceHighest,
              valueColor: const AlwaysStoppedAnimation<Color>(
                AppColors.primaryBlack,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationalInsightsCard() {
    final m = _metrics;
    if (m == null) return const SizedBox.shrink();
    final sttModelsRaw = _sttPool['models'];
    final sttSummary = sttModelsRaw is Map
        ? sttModelsRaw.entries
            .map((e) {
              final v = e.value is Map ? e.value as Map : const <dynamic, dynamic>{};
              return '${e.key}: ${v['healthy_keys'] ?? 0} ok';
            })
            .join(' • ')
        : '—';
    Widget row(String label, String val) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 4,
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              Expanded(
                flex: 6,
                child: Text(
                  val,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Operational Telemetry & STT Pool',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          row('Tokens (Today / Total)', '${_formatInt(m.dailyTokens)} / ${_formatInt(m.totalTokens)}'),
          row('Est. Cost (USD)', '\$${m.dailyEstCostUsd.toStringAsFixed(4)} / \$${m.totalEstCostUsd.toStringAsFixed(4)}'),
          row('Latency P50 / P95 / P99', '${m.p50LatencyMs} / ${m.p95LatencyMs} / ${m.p99LatencyMs} ms'),
          row('Tool Hit Rates', 'RAG ${m.ragHitPct}% • NKP ${m.nkpHitPct}% • Web ${m.webHitPct}%'),
          row('Feedback', '👍 ${m.feedbackUp} • 👎 ${m.feedbackDown} • ⚑ ${m.feedbackOpenReview} open'),
          row('Models', _formatBreakdown(m.modelBreakdown)),
          row('Languages', _formatBreakdown(m.languageBreakdown)),
          row('Platforms / Versions', '${_formatBreakdown(m.platformBreakdown)} | ${_formatBreakdown(m.appVersionBreakdown)}'),
          row('Errors', _formatBreakdown(m.errorCodeBreakdown)),
          row('STT Usage', '${m.sttGeminiHits} Gemini • ${m.sttFallbackHits} fallback'),
          row('STT Key Pool', sttSummary),
          row(
            'Firebase Admin SDK',
            _firebaseAdminSdkConfigured
                ? 'Connected'
                : (_firebaseAdminStatusNote.isNotEmpty ? _firebaseAdminStatusNote : 'Observed API users only'),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_useLiveBackend && _metrics != null) _buildOperationalInsightsCard(),
        ElevatedButton(
          onPressed: _isReindexing ? null : _triggerIndexSync,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primaryBlack,
            foregroundColor: AppColors.surfacePure,
            elevation: 0,
            minimumSize: const Size(double.infinity, 48),
            shape: const StadiumBorder(),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_isReindexing)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.surfacePure,
                  ),
                )
              else
                const Icon(Icons.sync, size: 16),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _isReindexing ? 'Re-Indexing Corpus…' : 'Trigger Index Sync',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.13,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ElevatedButton(
          onPressed: _showIngestionLogsSheet,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.surfaceHighest,
            foregroundColor: AppColors.textPrimary,
            elevation: 0,
            minimumSize: const Size(double.infinity, 48),
            shape: const StadiumBorder(),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.receipt_long_outlined, size: 16),
              SizedBox(width: 8),
              Flexible(
                child: Text(
                  'View Ingestion & Error Logs',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCorpusTabView() {
    final query = _corpusQuery.trim().toLowerCase();
    final filtered = _corpusDocs.where((d) {
      if (query.isEmpty) return true;
      return d.title.toLowerCase().contains(query) ||
          (d.actName?.toLowerCase().contains(query) ?? false) ||
          d.category.toLowerCase().contains(query) ||
          (d.fileName?.toLowerCase().contains(query) ?? false);
    }).toList(growable: false);
    final visible = filtered.take(50).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Statutory Corpus Registry',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: AppColors.textPrimary,
            letterSpacing: -0.18,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _telemetry != null
              ? '${_formatInt(_telemetry!.corpusDocuments)} indexed docs • ${_formatInt(_telemetry!.qdrantPoints)} vectors'
              : 'Upload Nepal Gazette, Muluki Samhita amendments, or NKP PDFs',
          style: const TextStyle(
            fontSize: 13,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 14),
        if (_useLiveBackend) ...[
          Material(
            color: AppColors.surfaceLow,
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Upload & Index Document',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final cat in _uploadCategories)
                      ChoiceChip(
                        label: Text(
                          cat,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _uploadCategory == cat,
                        onSelected: (_) {
                          setState(() {
                            _uploadCategory = cat;
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _actNameController,
                  decoration: InputDecoration(
                    hintText: 'Optional Act name (e.g. Muluki Dewani Samhita)',
                    hintStyle: const TextStyle(fontSize: 12),
                    isDense: true,
                    filled: true,
                    fillColor: AppColors.surfacePure,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: AppColors.hairline),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  key: const Key('admin_upload_corpus_button'),
                  onPressed: _isUploadingFile ? null : _pickAndUploadDocument,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryBlack,
                    foregroundColor: AppColors.surfacePure,
                    elevation: 0,
                    minimumSize: const Size(double.infinity, 44),
                    shape: const StadiumBorder(),
                  ),
                  icon: _isUploadingFile
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.surfacePure,
                          ),
                        )
                      : const Icon(Icons.upload_file_outlined, size: 16),
                  label: Text(
                    _isUploadingFile
                        ? 'Uploading & Indexing…'
                        : 'Upload Legal PDF / Doc',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('admin_reindex_corpus_button'),
                  onPressed: _isReindexing ? null : _triggerIndexSync,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    minimumSize: const Size(double.infinity, 42),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.sync, size: 16),
                  label: Text(
                    _isReindexing ? 'Re-Indexing…' : 'Re-Index Corpus',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('admin_corpus_search_field'),
            onChanged: (val) => setState(() => _corpusQuery = val),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Search indexed acts or files…',
              isDense: true,
              filled: true,
              fillColor: AppColors.surfacePure,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (visible.isNotEmpty) ...[
          for (int i = 0; i < visible.length; i++) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          visible[i].title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${visible[i].category} • ${visible[i].chunksCount} chunks • ${visible[i].status}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textOnVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_useLiveBackend)
                    IconButton(
                      tooltip: 'Remove from corpus',
                      icon: const Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: AppColors.textSecondary,
                      ),
                      onPressed: () => _deleteCorpusDoc(visible[i]),
                    ),
                ],
              ),
            ),
            if (i < visible.length - 1) const SizedBox(height: 8),
          ],
          if (filtered.length > visible.length) ...[
            const SizedBox(height: 8),
            Text(
              'Showing first ${visible.length} of ${filtered.length} matching documents.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ] else ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Text(
              _useLiveBackend
                  ? (_isLoadingTelemetry
                      ? 'Loading indexed documents from FastAPI…'
                      : 'No matching indexed documents loaded yet. Tap refresh or upload a PDF.')
                  : 'Constitution of Nepal (2072 B.S.), Muluki Dewani Samhita (2074 B.S.), Muluki Apradh Samhita (2074 B.S.).',
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildUsersTabView() {
    final service = _backendService;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Observed Users & Access Control',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: AppColors.textPrimary,
            letterSpacing: -0.18,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _firebaseAdminSdkConfigured
              ? 'Full Firebase Auth directory'
              : 'Live Firebase users observed by FastAPI + allowlisted admins',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 12),
        if (_useLiveBackend && service != null) ...[
          TextField(
            key: const Key('admin_users_search_field'),
            onChanged: (val) {
              _userQuery = val;
              unawaited(_loadUsersQuietly(service));
            },
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Search email, name, or UID…',
              isDense: true,
              filled: true,
              fillColor: AppColors.surfacePure,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final st in const <String>['all', 'active', 'suspended', 'admin'])
                ChoiceChip(
                  label: Text(
                    st.toUpperCase(),
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _userStatusFilter == st,
                  onSelected: (_) {
                    setState(() => _userStatusFilter = st);
                    unawaited(_loadUsersQuietly(service));
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        if (_users.isNotEmpty) ...[
          for (int i = 0; i < _users.length; i++) ...[
            Material(
              color: _users[i].suspended
                  ? AppColors.errorContainer
                  : AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('admin_user_row_${_users[i].uid}'),
                onTap: (_useLiveBackend && service != null)
                    ? () => unawaited(_openUserDetail(_users[i]))
                    : null,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _users[i].displayName,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _users[i].email.isNotEmpty
                                  ? _users[i].email
                                  : _users[i].uid,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${_users[i].accountStatus} • ${_users[i].requestCount} reqs • ${_users[i].chatCount} chats'
                              '${_users[i].totalTokens > 0 ? ' • ${_formatInt(_users[i].totalTokens)} tok (\$${_users[i].estCostUsd.toStringAsFixed(4)})' : ''}'
                              '${_users[i].lastPlatform.isNotEmpty ? ' • ${_users[i].lastPlatform}' : ''}'
                              '${_users[i].lastAppVersion.isNotEmpty ? ' ${_users[i].lastAppVersion}' : ''}'
                              '${_users[i].lastLanguage.isNotEmpty ? ' • ${_users[i].lastLanguage}' : ''}'
                              '${_users[i].lastSeenAt.isNotEmpty ? ' • ${_formatShortTimestamp(_users[i].lastSeenAt)}' : ''}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.textOnVariant,
                              ),
                            ),
                            if (_useLiveBackend && service != null) ...[
                              const SizedBox(height: 6),
                              const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Inspect',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.accentDeep,
                                    ),
                                  ),
                                  SizedBox(width: 2),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 14,
                                    color: AppColors.accentDeep,
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!_users[i].isAdmin && _useLiveBackend)
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => _toggleUserSuspension(_users[i]),
                              child: Text(
                                _users[i].suspended ? 'Reactivate' : 'Suspend',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: _users[i].suspended
                                      ? AppColors.textPrimary
                                      : AppColors.crimsonError,
                                ),
                              ),
                            ),
                            if (_firebaseAdminSdkConfigured && !_users[i].uid.startsWith('allowlist:'))
                              TextButton(
                                onPressed: () => _revokeUserSessions(_users[i]),
                                child: const Text(
                                  'Revoke Sessions',
                                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (i < _users.length - 1) const SizedBox(height: 8),
          ],
        ] else
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              _useLiveBackend
                  ? 'No matching users observed by the backend yet.'
                  : 'Admin allowlist: bhugol.gautam1@gmail.com',
              style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
          ),
      ],
    );
  }

  Widget _buildAuditConfigTabView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Runtime Guardrails & Audit Log',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w500,
            color: AppColors.textPrimary,
            letterSpacing: -0.18,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Persisted live in FastAPI SQLite and enforced on every request',
          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 12),
        if (_useLiveBackend) ...[
          Material(
            color: AppColors.surfaceLow,
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  key: const Key('admin_strict_grounding_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Strict Grounding Enforcement',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Forces RAG on and caps temperature at 0.2',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: _config.strictGrounding,
                  onChanged: (v) => setState(
                    () => _config = _config.copyWith(strictGrounding: v),
                  ),
                ),
                SwitchListTile(
                  key: const Key('admin_maintenance_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Maintenance Mode',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Returns HTTP 503 to non-admin API traffic',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: _config.maintenanceMode,
                  onChanged: (v) => setState(
                    () => _config = _config.copyWith(maintenanceMode: v),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Default Temperature: ${_config.defaultTemperature.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Slider(
                  min: 0.0,
                  max: 1.0,
                  divisions: 20,
                  value: _config.defaultTemperature,
                  onChanged: (v) => setState(
                    () => _config = _config.copyWith(defaultTemperature: v),
                  ),
                ),
                const Text(
                  'Max Output Tokens',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tok in _maxTokenOptions)
                      ChoiceChip(
                        label: Text('$tok', style: const TextStyle(fontSize: 11)),
                        selected: _config.defaultMaxTokens == tok,
                        onSelected: (_) => setState(
                          () => _config = _config.copyWith(defaultMaxTokens: tok),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Telemetry Retention (days)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final days in _retentionOptions)
                      ChoiceChip(
                        label: Text('${days}d', style: const TextStyle(fontSize: 11)),
                        selected: _config.retentionDays == days,
                        onSelected: (_) => setState(
                          () => _config = _config.copyWith(retentionDays: days),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                ElevatedButton(
                  key: const Key('admin_save_config_button'),
                  onPressed: _isSavingConfig ? null : _saveRuntimeConfig,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryBlack,
                    foregroundColor: AppColors.surfacePure,
                    elevation: 0,
                    minimumSize: const Size(double.infinity, 44),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(_isSavingConfig ? 'Saving…' : 'Save Config'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  key: const Key('admin_prune_logs_button'),
                  onPressed: _isPruningLogs ? null : _pruneOldLogs,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    minimumSize: const Size(double.infinity, 42),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    _isPruningLogs ? 'Pruning…' : 'Prune Old Logs',
                  ),
                ),
              ],
            ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        const Text(
          'Flagged Feedback Queue',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (_feedbackItems.isNotEmpty) ...[
          for (int i = 0; i < _feedbackItems.length; i++) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _feedbackItems[i].resolved
                    ? AppColors.surfaceLow
                    : AppColors.errorContainer,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_feedbackItems[i].rating.toUpperCase()} • ${_feedbackItems[i].reason.isNotEmpty ? _feedbackItems[i].reason : 'User report'}',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _resolveFeedbackItem(_feedbackItems[i]),
                        child: Text(
                          _feedbackItems[i].resolved ? 'Reopen' : 'Resolve',
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  if (_feedbackItems[i].queryExcerpt.isNotEmpty)
                    Text(
                      'Q: ${_feedbackItems[i].queryExcerpt}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textOnVariant),
                    ),
                  if (_feedbackItems[i].responseExcerpt.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        'A: ${_feedbackItems[i].responseExcerpt}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      ),
                    ),
                ],
              ),
            ),
            if (i < _feedbackItems.length - 1) const SizedBox(height: 8),
          ],
        ] else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Text(
              'No user-flagged or disliked responses.',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
          ),
        const SizedBox(height: 14),
        const Text(
          'Recent Audit Events',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (_auditEvents.isNotEmpty) ...[
          for (int i = 0; i < _auditEvents.length; i++) ...[
            _buildLogEntry(
              code: _auditEvents[i].code,
              title: _auditEvents[i].actorEmail.isNotEmpty
                  ? '${_auditEvents[i].title} (${_auditEvents[i].actorEmail})'
                  : _auditEvents[i].title,
              timestamp: _formatShortTimestamp(_auditEvents[i].tsIso),
              isAlert: _auditEvents[i].isAlert,
            ),
            if (i < _auditEvents.length - 1) const SizedBox(height: 8),
          ],
        ] else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Text(
              'No audit events logged yet.',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
          ),
      ],
    );
  }

  Widget _buildSecondaryTabView(int tabIndex) {
    if (tabIndex == 1) {
      return _buildCorpusTabView();
    }
    if (tabIndex == 2) {
      return _buildUsersTabView();
    }
    return _buildAuditConfigTabView();
  }

  Widget _buildFrostedBottomNav() {
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          height: 64,
          decoration: BoxDecoration(
            color: AppColors.surfacePure.withValues(alpha: 0.92),
            border: const Border(top: BorderSide(color: AppColors.hairline)),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  children: [
                    for (int i = 0; i < _navItems.length; i++)
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            setState(() {
                              _selectedNavIndex = i;
                            });
                            if (_scrollController.hasClients) {
                              _scrollController.jumpTo(0);
                            }
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            height: 52,
                            margin: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: _selectedNavIndex == i
                                  ? AppColors.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  _navItems[i].icon,
                                  size: 18,
                                  color: _selectedNavIndex == i
                                      ? AppColors.accentDeep
                                      : AppColors.textOnVariant,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  _navItems[i].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 14 / 11,
                                    fontWeight: _selectedNavIndex == i
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: _selectedNavIndex == i
                                        ? AppColors.accentDeep
                                        : AppColors.textOnVariant,
                                    letterSpacing: 0.44,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
