import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/app_colors.dart';
import '../../services/admin_backend_service.dart';
import '../../widgets/modern_ui.dart';

/// Admin User 360° Inspector screen displaying Auth metadata, usage KPIs,
/// full chat message metadata & raw JSON, memory/cases, canvas docs, and
/// telemetry activity logs for a single user.
class AdminUserDetailScreen extends StatefulWidget {
  final AdminObservedUser initialUser;
  final AdminBackendService backendService;
  final String? adminEmail;
  final Future<void> Function(AdminObservedUser user)? onToggleSuspend;
  final Future<void> Function(AdminObservedUser user)? onRevokeSessions;
  final Future<void> Function(AdminObservedUser user, String note)? onUpdateNote;

  const AdminUserDetailScreen({
    super.key,
    required this.initialUser,
    required this.backendService,
    this.adminEmail,
    this.onToggleSuspend,
    this.onRevokeSessions,
    this.onUpdateNote,
  });

  @override
  State<AdminUserDetailScreen> createState() => _AdminUserDetailScreenState();
}

class _AdminUserDetailScreenState extends State<AdminUserDetailScreen> {
  static final JsonEncoder _prettyJson = JsonEncoder.withIndent(
    '  ',
    (Object? value) => value.toString(),
  );

  AdminUserDetail? _detail;
  bool _isLoading = true;
  bool _isModerating = false;
  String? _error;

  String _chatFilter = '';
  final Set<String> _expandedChatIds = <String>{};
  final Set<String> _expandedMetaKeys = <String>{};
  final Set<String> _expandedCanvasIds = <String>{};
  final Map<String, List<AdminUserMessageItem>> _loadedMessagesByChat =
      <String, List<AdminUserMessageItem>>{};
  final Set<String> _loadingChatIds = <String>{};
  final Map<String, String> _chatLoadErrors = <String, String>{};

  AdminObservedUser get _activeUser => _detail?.profile ?? widget.initialUser;

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  Future<void> _loadDetail() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final fetched = await widget.backendService.fetchUserDetail(
        widget.initialUser.uid,
      );
      if (!mounted) return;
      setState(() {
        _detail = fetched;
        _isLoading = false;
        _error = null;
        for (final chat in fetched.chats) {
          final existing = _loadedMessagesByChat[chat.id];
          if (existing == null || existing.length <= chat.messages.length) {
            _loadedMessagesByChat[chat.id] = chat.messages;
          }
        }
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = err.toString();
      });
    }
  }

  Future<void> _loadAllMessages(AdminUserChatThread chat) async {
    if (_loadingChatIds.contains(chat.id)) return;
    setState(() {
      _loadingChatIds.add(chat.id);
      _chatLoadErrors.remove(chat.id);
    });
    try {
      final all = await widget.backendService.fetchUserChatMessages(
        _detail?.uid ?? widget.initialUser.uid,
        chat.id,
      );
      if (!mounted) return;
      setState(() {
        _loadedMessagesByChat[chat.id] = all;
        _loadingChatIds.remove(chat.id);
      });
      _showToast('Loaded ${all.length} messages.');
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loadingChatIds.remove(chat.id);
        _chatLoadErrors[chat.id] = err.toString();
      });
      _showToast('Failed to load messages: $err');
    }
  }

  void _copyText(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    _showToast('Copied $label to clipboard.');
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
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _handleToggleSuspend() async {
    final user = _activeUser;
    if (user.isAdmin || _isModerating) return;
    final willSuspend = !user.suspended;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfacePure,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          willSuspend ? 'Suspend User?' : 'Reactivate User?',
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          willSuspend
              ? 'This will block API access for ${user.email.isNotEmpty ? user.email : user.uid}.'
              : 'This will restore API access for ${user.email.isNotEmpty ? user.email : user.uid}.',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor:
                  willSuspend ? AppColors.crimsonError : AppColors.primaryBlack,
              foregroundColor: AppColors.surfacePure,
              shape: const StadiumBorder(),
            ),
            child: Text(willSuspend ? 'Suspend' : 'Reactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isModerating = true);
    try {
      if (widget.onToggleSuspend != null) {
        await widget.onToggleSuspend!(user);
      } else {
        await widget.backendService.updateUser(
          user.uid,
          suspended: willSuspend,
        );
        _showToast(
          willSuspend ? 'User suspended.' : 'User reactivated.',
        );
      }
      await _loadDetail();
    } catch (err) {
      _showToast('Action failed: $err');
    } finally {
      if (mounted) setState(() => _isModerating = false);
    }
  }

  Future<void> _handleRevokeSessions() async {
    final user = _activeUser;
    if (user.uid.startsWith('allowlist:') || _isModerating) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfacePure,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Revoke Active Sessions?',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          'Invalidates Firebase refresh tokens for ${user.email.isNotEmpty ? user.email : user.uid}.',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primaryBlack,
              foregroundColor: AppColors.surfacePure,
              shape: const StadiumBorder(),
            ),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isModerating = true);
    try {
      if (widget.onRevokeSessions != null) {
        await widget.onRevokeSessions!(user);
      } else {
        await widget.backendService.revokeUserSessions(user.uid);
        _showToast('Sessions revoked.');
      }
      await _loadDetail();
    } catch (err) {
      _showToast('Revoke failed: $err');
    } finally {
      if (mounted) setState(() => _isModerating = false);
    }
  }

  Future<void> _handleEditNote() async {
    final user = _activeUser;
    if (_isModerating) return;
    final savedNote = await showDialog<String>(
      context: context,
      builder: (_) => _EditNoteDialog(initialNote: user.note),
    );
    if (savedNote == null || !mounted) return;

    setState(() => _isModerating = true);
    try {
      if (widget.onUpdateNote != null) {
        await widget.onUpdateNote!(user, savedNote);
      } else {
        await widget.backendService.updateUser(user.uid, note: savedNote);
      }
      _showToast('Moderation note updated.');
      await _loadDetail();
    } catch (err) {
      _showToast('Note update failed: $err');
    } finally {
      if (mounted) setState(() => _isModerating = false);
    }
  }

  String _formatInt(int value) {
    final s = value.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  String _formatEpochMs(int? ms) {
    if (ms == null || ms <= 0) return '—';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return _formatDateTime(dt);
  }

  String _formatIso(String iso) {
    final trimmed = iso.trim();
    if (trimmed.isEmpty) return '—';
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) return trimmed;
    return _formatDateTime(parsed.toLocal());
  }

  String _formatDateTime(DateTime dt) {
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-$mo-$d $hh:$mm';
  }

  String _initialsFor(AdminObservedUser user, AdminUserAuthRecord? auth) {
    final source = user.displayName.trim().isNotEmpty
        ? user.displayName.trim()
        : (auth?.displayName.trim().isNotEmpty == true
            ? auth!.displayName.trim()
            : (user.email.trim().isNotEmpty ? user.email.trim() : user.uid));
    if (source.isEmpty) return '?';
    final parts = source
        .split(RegExp(r'[\s@._-]+'))
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return source.substring(0, source.length >= 2 ? 2 : 1).toUpperCase();
  }

  String _safePrettyJson(Object? value) {
    try {
      return _prettyJson.convert(value);
    } catch (_) {
      return value.toString();
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        key: const Key('admin_user_detail_screen'),
        backgroundColor: AppColors.surfacePure,
        body: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              Expanded(
                child: AuroraBackground(
                  child: RefreshIndicator(
                    color: AppColors.primaryBlack,
                    backgroundColor: AppColors.surfacePure,
                    notificationPredicate: (n) =>
                        n.metrics.axis == Axis.vertical && n.depth <= 2,
                    onRefresh: _loadDetail,
                    child: NestedScrollView(
                      headerSliverBuilder: (context, innerBoxIsScrolled) => [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                            child: _buildHeaderCard(),
                          ),
                        ),
                        SliverPersistentHeader(
                          pinned: true,
                          delegate: _PinnedTabBarDelegate(
                            child: Container(
                              decoration: const BoxDecoration(
                                color: AppColors.surfacePure,
                                border: Border(
                                  bottom: BorderSide(color: AppColors.hairline),
                                ),
                              ),
                              child: const TabBar(
                                isScrollable: true,
                                tabAlignment: TabAlignment.start,
                                labelColor: AppColors.accentDeep,
                                unselectedLabelColor: AppColors.textSecondary,
                                indicatorColor: AppColors.primaryBlack,
                                indicatorWeight: 2.5,
                                indicatorSize: TabBarIndicatorSize.label,
                                dividerColor: Colors.transparent,
                                labelPadding:
                                    EdgeInsets.symmetric(horizontal: 14),
                                labelStyle: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.1,
                                ),
                                unselectedLabelStyle: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                                tabs: [
                                  Tab(
                                    key: Key('admin_user_tab_overview'),
                                    text: 'Overview',
                                  ),
                                  Tab(
                                    key: Key('admin_user_tab_chats'),
                                    text: 'Chats & Meta',
                                  ),
                                  Tab(
                                    key: Key('admin_user_tab_memory'),
                                    text: 'Memory & Cases',
                                  ),
                                  Tab(
                                    key: Key('admin_user_tab_activity'),
                                    text: 'Canvas & Activity',
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                      body: TabBarView(
                        children: [
                          _wrapTabState(
                            detail == null ? null : _buildOverviewTab(detail),
                          ),
                          _wrapTabState(
                            detail == null ? null : _buildChatsTab(detail),
                          ),
                          _wrapTabState(
                            detail == null ? null : _buildMemoryTab(detail),
                          ),
                          _wrapTabState(
                            detail == null ? null : _buildActivityTab(detail),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    final adminEmail = widget.adminEmail?.trim() ?? '';
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: AppColors.surfacePure.withValues(alpha: 0.9),
            border: const Border(
              bottom: BorderSide(color: AppColors.hairline),
            ),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back',
                icon: const Icon(
                  Icons.arrow_back_rounded,
                  size: 20,
                  color: AppColors.textPrimary,
                ),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'User 360° Inspector',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.35,
                      ),
                    ),
                    if (adminEmail.isNotEmpty)
                      Text(
                        adminEmail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('admin_user_detail_refresh_button'),
                tooltip: 'Refresh user detail',
                onPressed: _isLoading ? null : _loadDetail,
                icon: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primaryBlack,
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: AppColors.textPrimary,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard() {
    final user = _activeUser;
    final auth = _detail?.authRecord;
    final displayName = user.displayName.trim().isNotEmpty
        ? user.displayName.trim()
        : (auth?.displayName.trim().isNotEmpty == true
            ? auth!.displayName.trim()
            : (user.email.isNotEmpty ? user.email : user.uid));
    final email = user.email.isNotEmpty ? user.email : (auth?.email ?? '');
    final verified = user.emailVerified || (auth?.emailVerified ?? false);
    final providers = <String>{
      ...user.providers,
      ...?auth?.providers,
    }.where((p) => p.trim().isNotEmpty).toList(growable: false);
    final phone = auth?.phoneNumber.trim() ?? '';
    final canRevoke = !user.uid.startsWith('allowlist:');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: user.suspended
              ? AppColors.crimsonError.withValues(alpha: 0.4)
              : AppColors.hairline,
        ),
        boxShadow: AppColors.softShadow(alpha: 0.05, blur: 18, y: 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  gradient: user.suspended ? null : AppColors.brandGradient,
                  color: user.suspended ? AppColors.errorContainer : null,
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: Text(
                  _initialsFor(user, auth),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: user.suspended
                        ? AppColors.onErrorContainer
                        : AppColors.surfacePure,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.3,
                      ),
                    ),
                    if (email.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      SelectableText(
                        email,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    InkWell(
                      key: const Key('admin_user_copy_uid_pill'),
                      borderRadius: BorderRadius.circular(9999),
                      onTap: () => _copyText(user.uid, 'UID'),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLow,
                          borderRadius: BorderRadius.circular(9999),
                          border: Border.all(color: AppColors.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                'UID: ${user.uid}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            const Icon(
                              Icons.copy_rounded,
                              size: 11.5,
                              color: AppColors.textMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _Pill(
                label: user.isAdmin ? 'ADMIN' : 'USER',
                bg: user.isAdmin ? AppColors.primaryBlack : AppColors.accentSoft,
                fg: user.isAdmin
                    ? AppColors.surfacePure
                    : AppColors.accentDeep,
              ),
              _Pill(
                label: user.suspended ? 'SUSPENDED' : user.accountStatus,
                bg: user.suspended
                    ? AppColors.errorContainer
                    : AppColors.surfaceLow,
                fg: user.suspended
                    ? AppColors.onErrorContainer
                    : AppColors.textPrimary,
              ),
              if (auth?.disabled == true)
                const _Pill(
                  label: 'AUTH DISABLED',
                  bg: AppColors.errorContainer,
                  fg: AppColors.onErrorContainer,
                ),
              _Pill(
                label: verified ? 'VERIFIED' : 'UNVERIFIED',
                bg: verified ? AppColors.accentSoft : AppColors.surfaceLow,
                fg: verified ? AppColors.accentDeep : AppColors.textMuted,
              ),
              for (final p in providers)
                _Pill(
                  label: p,
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                  icon: Icons.verified_user_outlined,
                ),
            ],
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(
                  Icons.phone_outlined,
                  size: 14,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SelectableText(
                    phone,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (user.note.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.hairline),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.sticky_note_2_outlined,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      user.note.trim(),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (user.isAdmin)
                const _Pill(
                  label: 'Admin Protected',
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textMuted,
                  icon: Icons.shield_outlined,
                )
              else
                FilledButton.icon(
                  key: const Key('admin_user_suspend_button'),
                  onPressed: _isModerating ? null : _handleToggleSuspend,
                  style: FilledButton.styleFrom(
                    backgroundColor: user.suspended
                        ? AppColors.primaryBlack
                        : AppColors.crimsonError,
                    foregroundColor: AppColors.surfacePure,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 34),
                    shape: const StadiumBorder(),
                  ),
                  icon: Icon(
                    user.suspended
                        ? Icons.check_circle_outline
                        : Icons.block_rounded,
                    size: 14,
                  ),
                  label: Text(
                    user.suspended ? 'Reactivate' : 'Suspend',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (canRevoke)
                OutlinedButton.icon(
                  key: const Key('admin_user_revoke_button'),
                  onPressed: _isModerating ? null : _handleRevokeSessions,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.hairline),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 34),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.logout_rounded, size: 14),
                  label: const Text(
                    'Revoke Sessions',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              OutlinedButton.icon(
                key: const Key('admin_user_edit_note_button'),
                onPressed: _isModerating ? null : _handleEditNote,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.hairline),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 34),
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.edit_note_rounded, size: 15),
                label: const Text(
                  'Edit Note',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _wrapTabState(Widget? content) {
    if (content == null) {
      if (_error != null) {
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            _buildErrorCard(_error!),
          ],
        );
      }
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: const [
          SizedBox(height: 36),
          Center(
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: AppColors.primaryBlack,
            ),
          ),
          SizedBox(height: 12),
          Center(
            child: Text(
              'Loading 360° user profile…',
              style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
            ),
          ),
        ],
      );
    }
    return content;
  }

  Widget _buildErrorCard(String message) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.errorContainer,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: AppColors.crimsonError.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 18,
                color: AppColors.onErrorContainer,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Failed to load user details',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            message,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.onErrorContainer,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('admin_user_retry_button'),
              onPressed: _loadDetail,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.crimsonError,
                foregroundColor: AppColors.surfacePure,
                shape: const StadiumBorder(),
              ),
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: const Text('Retry', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineErrorBanner() {
    if (_error == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _buildErrorCard(_error!),
    );
  }

  Widget _buildFirestoreBanner(bool connected) {
    if (connected) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 16,
            color: AppColors.textMuted,
          ),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Firestore is not connected on this server. Chat threads and canvas docs may be incomplete.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 1: Overview
  // ---------------------------------------------------------------------------

  Widget _buildOverviewTab(AdminUserDetail detail) {
    final u = detail.usage;
    final auth = detail.authRecord;
    final profile = detail.profile;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        _buildInlineErrorBanner(),
        _buildSectionTitle('Usage & Telemetry'),
        const SizedBox(height: 8),
        _buildKpiRow(
          _KpiTileData(
            label: 'Requests',
            value: _formatInt(u.totalRequests),
            icon: Icons.bolt_rounded,
          ),
          _KpiTileData(
            label: 'Chats',
            value: _formatInt(u.totalChats),
            icon: Icons.chat_bubble_outline_rounded,
          ),
        ),
        const SizedBox(height: 8),
        _buildKpiRow(
          _KpiTileData(
            label: 'Tokens',
            value: _formatInt(u.totalTokens),
            icon: Icons.token_outlined,
          ),
          _KpiTileData(
            label: 'Est. Cost',
            value: '\$${u.totalEstCostUsd.toStringAsFixed(4)}',
            icon: Icons.payments_outlined,
          ),
        ),
        const SizedBox(height: 8),
        _buildKpiRow(
          _KpiTileData(
            label: 'Errors',
            value: _formatInt(u.errorCount),
            icon: Icons.error_outline_rounded,
            accentColor: u.errorCount > 0 ? AppColors.crimsonError : null,
          ),
          _KpiTileData(
            label: 'Avg / P95 ms',
            value: '${u.avgLatencyMs} / ${u.p95LatencyMs}',
            icon: Icons.speed_rounded,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.mic_none_rounded,
                    size: 15,
                    color: AppColors.textPrimary,
                  ),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'STT & Feedback Snapshot',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _Pill(
                    label: 'STT Total: ${u.sttTotal}',
                    bg: AppColors.surfacePure,
                    fg: AppColors.textPrimary,
                  ),
                  _Pill(
                    label: 'Gemini: ${u.sttGeminiHits}',
                    bg: AppColors.accentSoft,
                    fg: AppColors.accentDeep,
                  ),
                  _Pill(
                    label: 'Fallback: ${u.sttFallbackHits}',
                    bg: AppColors.surfacePure,
                    fg: AppColors.textOnVariant,
                  ),
                  _Pill(
                    label: 'Up: ${profile.feedbackUp}',
                    bg: AppColors.surfacePure,
                    fg: AppColors.textPrimary,
                  ),
                  _Pill(
                    label: 'Down: ${profile.feedbackDown}',
                    bg: profile.feedbackDown > 0
                        ? AppColors.errorContainer
                        : AppColors.surfacePure,
                    fg: profile.feedbackDown > 0
                        ? AppColors.onErrorContainer
                        : AppColors.textPrimary,
                  ),
                  _Pill(
                    label: 'Flags: ${profile.feedbackFlags}',
                    bg: profile.feedbackFlags > 0
                        ? AppColors.errorContainer
                        : AppColors.surfacePure,
                    fg: profile.feedbackFlags > 0
                        ? AppColors.onErrorContainer
                        : AppColors.textPrimary,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _buildSectionTitle('Firebase Auth Metadata'),
        const SizedBox(height: 8),
        _Card(
          child: auth == null
              ? const Text(
                  'Firebase Auth record unavailable (Admin SDK unconfigured or user not found in Firebase Auth).',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _KeyValueRow('Created', _formatEpochMs(auth.creationMs)),
                    _KeyValueRow(
                      'Last Sign-In',
                      _formatEpochMs(auth.lastSignInMs),
                    ),
                    _KeyValueRow(
                      'Last Refresh',
                      _formatEpochMs(auth.lastRefreshMs),
                    ),
                    _KeyValueRow(
                      'Tokens Valid After',
                      _formatEpochMs(auth.tokensValidAfterMs),
                    ),
                    _KeyValueRow(
                      'Email Verified',
                      auth.emailVerified ? 'Yes' : 'No',
                    ),
                    _KeyValueRow('Disabled', auth.disabled ? 'Yes' : 'No'),
                    if (auth.phoneNumber.isNotEmpty)
                      _KeyValueRow('Phone', auth.phoneNumber),
                    if (auth.providers.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      const Text(
                        'Providers',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final p in auth.providers)
                            _Pill(
                              label: p,
                              bg: AppColors.surfaceLow,
                              fg: AppColors.textPrimary,
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),
                    _JsonViewerBox(
                      title: 'Custom Claims JSON',
                      jsonText: _safePrettyJson(auth.customClaims),
                      onCopy: () => _copyText(
                        _safePrettyJson(auth.customClaims),
                        'custom claims JSON',
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        _buildSectionTitle('Telemetry Breakdowns'),
        const SizedBox(height: 8),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildBreakdownGroup('Models', u.modelBreakdown),
              const Divider(height: 18, color: AppColors.hairline),
              _buildBreakdownGroup('Platforms', u.platformBreakdown),
              const Divider(height: 18, color: AppColors.hairline),
              _buildBreakdownGroup('App Versions', u.appVersionBreakdown),
              const Divider(height: 18, color: AppColors.hairline),
              _buildBreakdownGroup('Languages', u.languageBreakdown),
              const Divider(height: 18, color: AppColors.hairline),
              _buildBreakdownGroup(
                'Errors',
                u.errorCodeBreakdown,
                isError: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKpiRow(_KpiTileData left, _KpiTileData right) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _buildKpiTile(left)),
          const SizedBox(width: 8),
          Expanded(child: _buildKpiTile(right)),
        ],
      ),
    );
  }

  Widget _buildKpiTile(_KpiTileData data) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  data.label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMuted,
                    letterSpacing: 0.45,
                  ),
                ),
              ),
              Icon(
                data.icon,
                size: 14,
                color: data.accentColor ?? AppColors.textMuted,
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              data.value,
              maxLines: 1,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: data.accentColor ?? AppColors.textPrimary,
                letterSpacing: -0.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBreakdownGroup(
    String title,
    Map<String, int> map, {
    bool isError = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        if (map.isEmpty)
          const Text(
            'None recorded',
            style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final entry in map.entries)
                _Pill(
                  label: '${entry.key}: ${entry.value}',
                  bg: isError ? AppColors.errorContainer : AppColors.accentSoft,
                  fg: isError
                      ? AppColors.onErrorContainer
                      : AppColors.accentDeep,
                ),
            ],
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 2: Chats & Meta
  // ---------------------------------------------------------------------------

  Widget _buildChatsTab(AdminUserDetail detail) {
    final q = _chatFilter.trim().toLowerCase();
    final chats = detail.chats.where((c) {
      if (q.isEmpty) return true;
      return c.title.toLowerCase().contains(q) ||
          c.lastMessage.toLowerCase().contains(q) ||
          c.id.toLowerCase().contains(q);
    }).toList(growable: false);

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        _buildInlineErrorBanner(),
        _buildFirestoreBanner(detail.firestoreConnected),
        _buildSectionTitle('Chat Threads (${detail.chats.length})'),
        const SizedBox(height: 8),
        if (detail.chats.isNotEmpty) ...[
          TextField(
            onChanged: (v) => setState(() => _chatFilter = v),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Filter chats by title or message…',
              hintStyle:
                  const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
              isDense: true,
              filled: true,
              fillColor: AppColors.surfacePure,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (chats.isEmpty)
          const _EmptyCard('No chat threads found for this user.')
        else
          for (final chat in chats) ...[
            _buildChatCard(chat),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildChatCard(AdminUserChatThread chat) {
    final isExpanded = _expandedChatIds.contains(chat.id);
    final loadedMessages = _loadedMessagesByChat[chat.id] ?? chat.messages;
    final hasMoreMessages = chat.messageCount > loadedMessages.length;
    final isLoadingMore = _loadingChatIds.contains(chat.id);
    final loadErr = _chatLoadErrors[chat.id];

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: Key('admin_chat_card_${chat.id}'),
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedChatIds.remove(chat.id);
                } else {
                  _expandedChatIds.add(chat.id);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (chat.pinned) ...[
                              const Icon(
                                Icons.push_pin_rounded,
                                size: 14,
                                color: AppColors.accentDeep,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Expanded(
                              child: Text(
                                chat.title.trim().isNotEmpty
                                    ? chat.title.trim()
                                    : 'Untitled Chat',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _Pill(
                              label: '${chat.messageCount} msgs',
                              bg: AppColors.accentSoft,
                              fg: AppColors.accentDeep,
                            ),
                            if (chat.language.isNotEmpty)
                              _Pill(
                                label: chat.language.toUpperCase(),
                                bg: AppColors.surfaceLow,
                                fg: AppColors.textOnVariant,
                              ),
                            if (chat.pinned)
                              const _Pill(
                                label: 'PINNED',
                                bg: AppColors.primaryBlack,
                                fg: AppColors.surfacePure,
                              ),
                            if (chat.updatedAt.isNotEmpty)
                              _Pill(
                                label: _formatIso(chat.updatedAt),
                                bg: AppColors.surfaceLow,
                                fg: AppColors.textMuted,
                              ),
                          ],
                        ),
                        if (!isExpanded && chat.lastMessage.trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            chat.lastMessage.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    isExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: AppColors.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            const Divider(height: 1, color: AppColors.hairline),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (loadedMessages.isEmpty)
                    const Text(
                      'No messages loaded in this thread.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    )
                  else
                    for (int i = 0; i < loadedMessages.length; i++) ...[
                      _buildMessageCard(chat.id, loadedMessages[i], i),
                      if (i < loadedMessages.length - 1)
                        const SizedBox(height: 8),
                    ],
                  if (loadErr != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      loadErr,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.crimsonError,
                      ),
                    ),
                  ],
                  if (hasMoreMessages) ...[
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      key: Key('load_all_messages_${chat.id}'),
                      onPressed: isLoadingMore
                          ? null
                          : () => _loadAllMessages(chat),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textPrimary,
                        side: const BorderSide(color: AppColors.hairline),
                        shape: const StadiumBorder(),
                      ),
                      icon: isLoadingMore
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primaryBlack,
                              ),
                            )
                          : const Icon(Icons.download_rounded, size: 15),
                      label: Text(
                        isLoadingMore
                            ? 'Loading messages…'
                            : 'Load all messages (${loadedMessages.length}/${chat.messageCount})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMessageCard(
    String chatId,
    AdminUserMessageItem msg,
    int index,
  ) {
    final metaKey = '$chatId:${msg.id}:$index';
    final isMetaOpen = _expandedMetaKeys.contains(metaKey);
    final isUser = msg.sender.toUpperCase() == 'USER';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isUser ? AppColors.surfaceLow : AppColors.surfacePure,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: msg.flagged
              ? AppColors.crimsonError.withValues(alpha: 0.45)
              : AppColors.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Pill(
                label: msg.sender.isNotEmpty
                    ? msg.sender.toUpperCase()
                    : 'MESSAGE',
                bg: isUser ? AppColors.primaryBlack : AppColors.accentSoft,
                fg: isUser ? AppColors.surfacePure : AppColors.accentDeep,
              ),
              if (msg.createdAt.isNotEmpty)
                Text(
                  _formatIso(msg.createdAt),
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textMuted,
                  ),
                ),
              if (msg.usedRag)
                const _Pill(
                  label: 'RAG',
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (msg.usedNkp)
                const _Pill(
                  label: 'NKP',
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (msg.hasCanvasDoc)
                const _Pill(
                  label: 'CANVAS',
                  bg: AppColors.surfaceContainer,
                  fg: AppColors.textPrimary,
                ),
              if (msg.flagged)
                const _Pill(
                  label: 'FLAGGED',
                  bg: AppColors.errorContainer,
                  fg: AppColors.onErrorContainer,
                ),
              if (msg.feedback.isNotEmpty)
                _Pill(
                  label: 'FB: ${msg.feedback}',
                  bg: AppColors.surfaceContainer,
                  fg: AppColors.textPrimary,
                ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            msg.content,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          InkWell(
            key: Key('msg_meta_toggle_${msg.id.isNotEmpty ? msg.id : index}'),
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              setState(() {
                if (isMetaOpen) {
                  _expandedMetaKeys.remove(metaKey);
                } else {
                  _expandedMetaKeys.add(metaKey);
                }
              });
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: isUser ? AppColors.surfacePure : AppColors.surfaceLow,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.hairline),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.data_object_rounded,
                    size: 14,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Metadata',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  Icon(
                    isMetaOpen
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: AppColors.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (isMetaOpen) ...[
            const SizedBox(height: 8),
            _buildMessageMetadataBody(msg),
          ],
        ],
      ),
    );
  }

  Widget _buildMessageMetadataBody(AdminUserMessageItem msg) {
    final rawJson = _safePrettyJson(msg.rawMeta);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceCanvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _KeyValueRow('Sender', msg.sender.isNotEmpty ? msg.sender : '—'),
          _KeyValueRow('Created At', _formatIso(msg.createdAt)),
          _KeyValueRow('Used RAG', msg.usedRag ? 'true' : 'false'),
          _KeyValueRow('Used NKP', msg.usedNkp ? 'true' : 'false'),
          _KeyValueRow('Has Canvas Doc', msg.hasCanvasDoc ? 'true' : 'false'),
          if (msg.canvasDocId.isNotEmpty)
            _KeyValueRow('Canvas Doc ID', msg.canvasDocId),
          _KeyValueRow(
            'Feedback',
            msg.feedback.isNotEmpty ? msg.feedback : 'none',
          ),
          _KeyValueRow('Flagged', msg.flagged ? 'true' : 'false'),
          if (msg.citations.isNotEmpty) ...[
            const SizedBox(height: 6),
            _buildMiniLabel('Citations (${msg.citations.length})'),
            const SizedBox(height: 4),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final c in msg.citations)
                  _Pill(
                    label: c,
                    bg: AppColors.surfacePure,
                    fg: AppColors.textPrimary,
                  ),
              ],
            ),
          ],
          if (msg.citationDetails.isNotEmpty) ...[
            const SizedBox(height: 8),
            _JsonViewerBox(
              title: 'Citation Details (${msg.citationDetails.length})',
              jsonText: _safePrettyJson(msg.citationDetails),
              onCopy: () => _copyText(
                _safePrettyJson(msg.citationDetails),
                'citation details',
              ),
            ),
          ],
          if (msg.nkpPrecedents.isNotEmpty) ...[
            const SizedBox(height: 8),
            _JsonViewerBox(
              title: 'NKP Precedents (${msg.nkpPrecedents.length})',
              jsonText: _safePrettyJson(msg.nkpPrecedents),
              onCopy: () => _copyText(
                _safePrettyJson(msg.nkpPrecedents),
                'NKP precedents',
              ),
            ),
          ],
          if (msg.toolSteps.isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildMiniLabel('Tool Steps (${msg.toolSteps.length})'),
            const SizedBox(height: 4),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final step in msg.toolSteps)
                  _Pill(
                    label: step,
                    bg: AppColors.surfacePure,
                    fg: AppColors.textOnVariant,
                  ),
              ],
            ),
          ],
          if (msg.takeaways.isNotEmpty) ...[
            const SizedBox(height: 8),
            _JsonViewerBox(
              title: 'Takeaways (${msg.takeaways.length})',
              jsonText: _safePrettyJson(msg.takeaways),
              onCopy: () => _copyText(
                _safePrettyJson(msg.takeaways),
                'takeaways',
              ),
            ),
          ],
          if (msg.thinking.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildMiniLabel('Thinking'),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.surfacePure,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.hairline),
              ),
              child: SelectableText(
                msg.thinking.trim(),
                style: const TextStyle(
                  fontSize: 11,
                  fontFamily: 'monospace',
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _JsonViewerBox(
            title: 'Raw Metadata JSON',
            jsonText: rawJson,
            onCopy: () => _copyText(rawJson, 'raw metadata JSON'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 3: Memory & Cases
  // ---------------------------------------------------------------------------

  Widget _buildMemoryTab(AdminUserDetail detail) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        _buildInlineErrorBanner(),
        _buildSectionTitle('Personalization Prefs'),
        const SizedBox(height: 8),
        _Card(
          child: detail.memoryPrefs.isEmpty
              ? const Text(
                  'No personalization preferences recorded.',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in detail.memoryPrefs.entries)
                      _KeyValueRow(
                        entry.key,
                        entry.value is List || entry.value is Map
                            ? _safePrettyJson(entry.value)
                            : (entry.value?.toString() ?? '—'),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        _buildSectionTitle('User Profile Memory (${detail.userMemory.length})'),
        const SizedBox(height: 8),
        if (detail.userMemory.isEmpty)
          const _EmptyCard('No user profile memory entries.')
        else
          for (final item in detail.userMemory) ...[
            _buildMemoryItemCard(item),
            const SizedBox(height: 8),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle('Saved Info Memory (${detail.savedMemory.length})'),
        const SizedBox(height: 8),
        if (detail.savedMemory.isEmpty)
          const _EmptyCard('No saved info memory entries.')
        else
          for (final item in detail.savedMemory) ...[
            _buildMemoryItemCard(item),
            const SizedBox(height: 8),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle(
          'Recent Episodic FTS5 Turns (${detail.memoryRecentTurns.length})',
        ),
        const SizedBox(height: 8),
        if (detail.memoryRecentTurns.isEmpty)
          const _EmptyCard('No episodic memory turns indexed.')
        else
          for (final turn in detail.memoryRecentTurns) ...[
            _buildMemoryTurnCard(turn),
            const SizedBox(height: 8),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle('Court Cases (${detail.cases.length})'),
        const SizedBox(height: 8),
        if (detail.cases.isEmpty)
          const _EmptyCard('No court cases tracked.')
        else
          for (final c in detail.cases) ...[
            _buildCaseCard(c),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildMemoryItemCard(AdminUserMemoryItem item) {
    final isHighPriority = item.priorityPct >= 75;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              if (item.bucket.isNotEmpty)
                _Pill(
                  label: item.bucket.toUpperCase(),
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textPrimary,
                ),
              if (item.kind.isNotEmpty)
                _Pill(
                  label: item.kind.toUpperCase(),
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              _Pill(
                label: '${item.priorityPct}%',
                bg: isHighPriority
                    ? AppColors.primaryBlack
                    : AppColors.surfaceContainer,
                fg: isHighPriority
                    ? AppColors.surfacePure
                    : AppColors.textPrimary,
              ),
              if (item.eventDate.isNotEmpty)
                _Pill(
                  label: item.eventDate,
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textPrimary,
                  icon: Icons.event_outlined,
                ),
              if (item.isPast)
                const _Pill(
                  label: 'PAST',
                  bg: AppColors.errorContainer,
                  fg: AppColors.onErrorContainer,
                ),
              if (item.pinned)
                const _Pill(
                  label: 'PINNED',
                  bg: AppColors.primaryBlack,
                  fg: AppColors.surfacePure,
                ),
              if (item.source.isNotEmpty)
                _Pill(
                  label: 'src: ${item.source}',
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textMuted,
                ),
              _Pill(
                label: 'hits: ${item.accessCount}',
                bg: AppColors.surfaceLow,
                fg: AppColors.textMuted,
              ),
              if (item.displayDate.isNotEmpty &&
                  item.displayDate != item.eventDate)
                _Pill(
                  label: item.displayDate,
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            item.content,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: AppColors.textPrimary,
            ),
          ),
          if (item.createdAt.isNotEmpty || item.updatedAt.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Created ${_formatIso(item.createdAt)} • Updated ${_formatIso(item.updatedAt)}',
              style: const TextStyle(
                fontSize: 10.5,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMemoryTurnCard(AdminUserMemoryTurn turn) {
    final isHighPriority = turn.priorityPct >= 75;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              _Pill(
                label: turn.role.isNotEmpty ? turn.role.toUpperCase() : 'TURN',
                bg: AppColors.surfacePure,
                fg: AppColors.textPrimary,
              ),
              _Pill(
                label: '${turn.priorityPct}%',
                bg: isHighPriority
                    ? AppColors.primaryBlack
                    : AppColors.accentSoft,
                fg: isHighPriority
                    ? AppColors.surfacePure
                    : AppColors.accentDeep,
              ),
              if (turn.eventDate.isNotEmpty)
                _Pill(
                  label: turn.eventDate,
                  bg: AppColors.surfacePure,
                  fg: AppColors.textPrimary,
                  icon: Icons.event_outlined,
                ),
              if (turn.chatId.isNotEmpty)
                _Pill(
                  label: 'chat: ${turn.chatId}',
                  bg: AppColors.surfacePure,
                  fg: AppColors.textMuted,
                ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            turn.content,
            style: const TextStyle(
              fontSize: 12,
              height: 1.4,
              color: AppColors.textPrimary,
            ),
          ),
          if (turn.createdAt.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _formatIso(turn.createdAt),
              style: const TextStyle(
                fontSize: 10.5,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCaseCard(AdminUserCaseItem c) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.title.isNotEmpty ? c.title : 'Untitled Case',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (c.caseNo.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Case No: ${c.caseNo}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _Pill(
                label: (c.status.isNotEmpty ? c.status : 'ACTIVE').toUpperCase(),
                bg: AppColors.accentSoft,
                fg: AppColors.accentDeep,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (c.court.isNotEmpty) _KeyValueRow('Court', c.court),
          if (c.parties.isNotEmpty) _KeyValueRow('Parties', c.parties),
          if (c.caseType.isNotEmpty) _KeyValueRow('Type', c.caseType),
          if (c.nextDate.isNotEmpty)
            _KeyValueRow(
              'Next Date',
              c.dateKind.isNotEmpty
                  ? '${c.nextDate} (${c.dateKind})'
                  : c.nextDate,
            ),
          if (c.notes.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              c.notes.trim(),
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (c.events.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Divider(height: 1, color: AppColors.hairline),
            const SizedBox(height: 8),
            _buildMiniLabel('Events (${c.events.length})'),
            const SizedBox(height: 6),
            for (final ev in c.events) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (ev['event_date']?.toString().isNotEmpty == true)
                      Text(
                        '${ev['event_date']}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    if (ev['outcome']?.toString().isNotEmpty == true)
                      Text(
                        '${ev['outcome']}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    if ((ev['previous_next_date']?.toString().isNotEmpty ==
                            true) ||
                        (ev['new_next_date']?.toString().isNotEmpty == true))
                      Text(
                        'Next: ${ev['previous_next_date'] ?? '—'} → ${ev['new_next_date'] ?? '—'}',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 4: Canvas & Activity
  // ---------------------------------------------------------------------------

  Widget _buildActivityTab(AdminUserDetail detail) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        _buildInlineErrorBanner(),
        _buildFirestoreBanner(detail.firestoreConnected),
        _buildSectionTitle('Canvas Documents (${detail.canvasDocs.length})'),
        const SizedBox(height: 8),
        if (detail.canvasDocs.isEmpty)
          const _EmptyCard('No canvas documents created yet.')
        else
          for (final doc in detail.canvasDocs) ...[
            _buildCanvasDocCard(doc),
            const SizedBox(height: 10),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle('API Events (${detail.apiEvents.length})'),
        const SizedBox(height: 8),
        if (detail.apiEvents.isEmpty)
          const _EmptyCard('No API telemetry events logged for this user.')
        else
          for (final ev in detail.apiEvents) ...[
            _buildApiEventCard(ev),
            const SizedBox(height: 8),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle('STT Events (${detail.sttEvents.length})'),
        const SizedBox(height: 8),
        if (detail.sttEvents.isEmpty)
          const _EmptyCard('No speech-to-text events logged for this user.')
        else
          for (final stt in detail.sttEvents) ...[
            _buildSttEventCard(stt),
            const SizedBox(height: 8),
          ],
        const SizedBox(height: 16),
        _buildSectionTitle('Feedback Flags (${detail.feedback.length})'),
        const SizedBox(height: 8),
        if (detail.feedback.isEmpty)
          const _EmptyCard('No feedback entries from this user.')
        else
          for (final fb in detail.feedback) ...[
            _buildFeedbackCard(fb),
            const SizedBox(height: 8),
          ],
      ],
    );
  }

  Widget _buildCanvasDocCard(AdminUserCanvasDoc doc) {
    final isExpanded = _expandedCanvasIds.contains(doc.id);
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            doc.title.isNotEmpty ? doc.title : 'Untitled Document',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              if (doc.docType.isNotEmpty)
                _Pill(
                  label: doc.docType.toUpperCase(),
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (doc.language.isNotEmpty)
                _Pill(
                  label: doc.language.toUpperCase(),
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                ),
              _Pill(
                label: '${doc.wordCount} words',
                bg: AppColors.surfaceLow,
                fg: AppColors.textPrimary,
              ),
              if (doc.updatedAt.isNotEmpty)
                _Pill(
                  label: _formatIso(doc.updatedAt),
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textMuted,
                ),
            ],
          ),
          if (doc.summary.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              doc.summary.trim(),
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (doc.citations.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final c in doc.citations)
                  _Pill(
                    label: c,
                    bg: AppColors.surfaceLow,
                    fg: AppColors.textPrimary,
                  ),
              ],
            ),
          ],
          if (doc.contentMarkdown.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            InkWell(
              key: Key('canvas_preview_toggle_${doc.id}'),
              borderRadius: BorderRadius.circular(10),
              onTap: () {
                setState(() {
                  if (isExpanded) {
                    _expandedCanvasIds.remove(doc.id);
                  } else {
                    _expandedCanvasIds.add(doc.id);
                  }
                });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.description_outlined,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Markdown Preview',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Icon(
                      isExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: AppColors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
            if (isExpanded) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.surfaceCanvas,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: InkWell(
                        onTap: () => _copyText(
                          doc.contentMarkdown,
                          'canvas markdown',
                        ),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.copy_rounded,
                                size: 12,
                                color: AppColors.textMuted,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Copy',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    SelectableText(
                      doc.contentMarkdown,
                      style: const TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        fontFamily: 'monospace',
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildApiEventCard(AdminUserApiEvent ev) {
    final isErr = ev.statusCode >= 400 || ev.errorCode.isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isErr
            ? AppColors.errorContainer.withValues(alpha: 0.45)
            : AppColors.surfacePure,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isErr
              ? AppColors.crimsonError.withValues(alpha: 0.35)
              : AppColors.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _Pill(
                label: ev.method.isNotEmpty ? ev.method.toUpperCase() : 'REQ',
                bg: AppColors.primaryBlack,
                fg: AppColors.surfacePure,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  ev.path,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _Pill(
                label: '${ev.statusCode}',
                bg: isErr ? AppColors.crimsonError : AppColors.surfaceLow,
                fg: isErr ? AppColors.surfacePure : AppColors.textPrimary,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              _Pill(
                label: '${ev.latencyMs} ms',
                bg: AppColors.surfaceLow,
                fg: AppColors.textPrimary,
              ),
              if (ev.totalTokens > 0)
                _Pill(
                  label: '${ev.totalTokens} tok',
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textPrimary,
                ),
              if (ev.estCostUsd > 0)
                _Pill(
                  label: '\$${ev.estCostUsd.toStringAsFixed(5)}',
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                ),
              if (ev.modelUsed.isNotEmpty)
                _Pill(
                  label: ev.modelUsed,
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (ev.platform.isNotEmpty)
                _Pill(
                  label: ev.platform,
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                ),
              if (ev.appVersion.isNotEmpty)
                _Pill(
                  label: ev.appVersion,
                  bg: AppColors.surfaceLow,
                  fg: AppColors.textOnVariant,
                ),
              if (ev.usedRag)
                const _Pill(
                  label: 'RAG',
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (ev.usedNkp)
                const _Pill(
                  label: 'NKP',
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (ev.usedWeb)
                const _Pill(
                  label: 'WEB',
                  bg: AppColors.accentSoft,
                  fg: AppColors.accentDeep,
                ),
              if (ev.errorCode.isNotEmpty)
                _Pill(
                  label: ev.errorCode,
                  bg: AppColors.errorContainer,
                  fg: AppColors.onErrorContainer,
                ),
            ],
          ),
          if (ev.detail.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              ev.detail.trim(),
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (ev.tsIso.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _formatIso(ev.tsIso),
              style: const TextStyle(
                fontSize: 10.5,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSttEventCard(AdminUserSttEvent stt) {
    final isErr = !stt.ok;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isErr
            ? AppColors.errorContainer.withValues(alpha: 0.4)
            : AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              _Pill(
                label: stt.ok ? 'OK' : 'ERR',
                bg: isErr ? AppColors.crimsonError : AppColors.primaryBlack,
                fg: AppColors.surfacePure,
              ),
              if (stt.modelUsed.isNotEmpty)
                _Pill(
                  label: stt.modelUsed,
                  bg: AppColors.surfacePure,
                  fg: AppColors.textPrimary,
                ),
              if (stt.mode.isNotEmpty)
                _Pill(
                  label: stt.mode,
                  bg: AppColors.surfacePure,
                  fg: AppColors.textOnVariant,
                ),
              if (stt.locale.isNotEmpty)
                _Pill(
                  label: stt.locale,
                  bg: AppColors.surfacePure,
                  fg: AppColors.textOnVariant,
                ),
              _Pill(
                label: '${stt.latencyMs} ms',
                bg: AppColors.surfacePure,
                fg: AppColors.textPrimary,
              ),
              if (stt.usedFallback)
                const _Pill(
                  label: 'FALLBACK',
                  bg: AppColors.errorContainer,
                  fg: AppColors.onErrorContainer,
                ),
            ],
          ),
          if (stt.tsIso.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              _formatIso(stt.tsIso),
              style: const TextStyle(
                fontSize: 10.5,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFeedbackCard(AdminFeedbackItem fb) {
    final isAlert = !fb.resolved &&
        (fb.rating.toLowerCase() == 'flag' ||
            fb.rating.toLowerCase() == 'down');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isAlert ? AppColors.errorContainer : AppColors.surfacePure,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isAlert
              ? AppColors.crimsonError.withValues(alpha: 0.35)
              : AppColors.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              _Pill(
                label: fb.rating.toUpperCase(),
                bg: isAlert ? AppColors.crimsonError : AppColors.primaryBlack,
                fg: AppColors.surfacePure,
              ),
              _Pill(
                label: fb.resolved ? 'RESOLVED' : 'OPEN',
                bg: AppColors.surfacePure,
                fg: isAlert ? AppColors.onErrorContainer : AppColors.textPrimary,
              ),
              if (fb.modelUsed.isNotEmpty)
                _Pill(
                  label: fb.modelUsed,
                  bg: AppColors.surfacePure,
                  fg: AppColors.textOnVariant,
                ),
            ],
          ),
          if (fb.reason.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              fb.reason.trim(),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: isAlert
                    ? AppColors.onErrorContainer
                    : AppColors.textPrimary,
              ),
            ),
          ],
          if (fb.queryExcerpt.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(
              'Q: ${fb.queryExcerpt.trim()}',
              style: TextStyle(
                fontSize: 11.5,
                color: isAlert
                    ? AppColors.onErrorContainer
                    : AppColors.textOnVariant,
              ),
            ),
          ],
          if (fb.responseExcerpt.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            SelectableText(
              'A: ${fb.responseExcerpt.trim()}',
              style: TextStyle(
                fontSize: 11.5,
                color: isAlert
                    ? AppColors.onErrorContainer
                    : AppColors.textSecondary,
              ),
            ),
          ],
          if (fb.citations.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final c in fb.citations)
                  _Pill(
                    label: c,
                    bg: AppColors.surfacePure,
                    fg: AppColors.textPrimary,
                  ),
              ],
            ),
          ],
          if (fb.resolutionNote.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Resolution: ${fb.resolutionNote.trim()}',
              style: const TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (fb.tsIso.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _formatIso(fb.tsIso),
              style: TextStyle(
                fontSize: 10.5,
                color: isAlert
                    ? AppColors.onErrorContainer.withValues(alpha: 0.75)
                    : AppColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
        letterSpacing: -0.2,
      ),
    );
  }

  Widget _buildMiniLabel(String label) {
    return Text(
      label.toUpperCase(),
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: AppColors.textMuted,
        letterSpacing: 0.4,
      ),
    );
  }
}

class _KpiTileData {
  final String label;
  final String value;
  final IconData icon;
  final Color? accentColor;

  const _KpiTileData({
    required this.label,
    required this.value,
    required this.icon,
    this.accentColor,
  });
}

class _PinnedTabBarDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;

  const _PinnedTabBarDelegate({required this.child});

  @override
  double get minExtent => 48;

  @override
  double get maxExtent => 48;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox.expand(child: child);
  }

  @override
  bool shouldRebuild(covariant _PinnedTabBarDelegate oldDelegate) =>
      child != oldDelegate.child;
}

class _EditNoteDialog extends StatefulWidget {
  final String initialNote;

  const _EditNoteDialog({required this.initialNote});

  @override
  State<_EditNoteDialog> createState() => _EditNoteDialogState();
}

class _EditNoteDialogState extends State<_EditNoteDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surfacePure,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text(
        'Edit Moderation Note',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
      content: TextField(
        controller: _controller,
        maxLines: 4,
        minLines: 2,
        decoration: InputDecoration(
          hintText: 'Internal admin note…',
          hintStyle: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          filled: true,
          fillColor: AppColors.surfaceLow,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppColors.hairline),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text(
            'Cancel',
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primaryBlack,
            foregroundColor: AppColors.surfacePure,
            shape: const StadiumBorder(),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;

  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
      ),
      child: child,
    );
  }
}

class _EmptyCard extends StatelessWidget {
  final String text;

  const _EmptyCard(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;
  final IconData? icon;

  const _Pill({
    required this.label,
    required this.bg,
    required this.fg,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(9999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  final String label;
  final String value;

  const _KeyValueRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textMuted,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: SelectableText(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _JsonViewerBox extends StatelessWidget {
  final String title;
  final String jsonText;
  final VoidCallback onCopy;

  const _JsonViewerBox({
    required this.title,
    required this.jsonText,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(9999),
                onTap: onCopy,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.copy_rounded,
                        size: 12,
                        color: AppColors.textMuted,
                      ),
                      SizedBox(width: 4),
                      Text(
                        'Copy',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(
              jsonText,
              style: const TextStyle(
                fontSize: 10.5,
                height: 1.4,
                fontFamily: 'monospace',
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
