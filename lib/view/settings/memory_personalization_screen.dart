import 'dart:async';

import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../services/app_update_service.dart';
import '../../services/user_memory_service.dart';
import '../widgets/app_update_dialog.dart';

/// Clean, minimal Gemini-style Personalization & Saved Info screen.
class MemoryPersonalizationScreen extends StatefulWidget {
  final UserMemoryService memoryService;
  final bool isNepali;

  const MemoryPersonalizationScreen({
    super.key,
    required this.memoryService,
    this.isNepali = false,
  });

  @override
  State<MemoryPersonalizationScreen> createState() =>
      _MemoryPersonalizationScreenState();
}

class _MemoryPersonalizationScreenState
    extends State<MemoryPersonalizationScreen> {
  final AppUpdateService _updateService = AppUpdateService();
  AppVersionInfo _installedVersion = AppUpdateService.fallbackVersion;
  bool _checkingUpdates = false;
  String? _updateStatusMessage;

  String _tr(String en, String np) => widget.isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    widget.memoryService.addListener(_onChanged);
    unawaited(
      widget.memoryService.refreshMemory(),
    );
    unawaited(_loadAppVersion());
  }

  Future<void> _loadAppVersion() async {
    final ver = await _updateService.getInstalledVersion();
    if (!mounted) return;
    setState(() => _installedVersion = ver);
  }

  Future<void> _checkUpdates() async {
    if (_checkingUpdates) return;
    setState(() {
      _checkingUpdates = true;
      _updateStatusMessage = null;
    });
    try {
      final info = await _updateService.checkForUpdate();
      if (!mounted) return;
      if (info == null) {
        setState(() {
          _updateStatusMessage = _tr(
            'You are on the latest version.',
            'तपाईं नवीनतम संस्करणमा हुनुहुन्छ।',
          );
        });
      } else {
        await showAppUpdateDialog(context, info, service: _updateService);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _updateStatusMessage = _tr(
          'Could not check for updates right now.',
          'अहिले अपडेट जाँच्न सकिएन।',
        );
      });
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  @override
  void dispose() {
    widget.memoryService.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _showAddDialog(String bucket) async {
    final controller = TextEditingController();
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
          backgroundColor: AppColors.surfacePure,
          title: Text(
            bucket == 'user'
                ? _tr('About you', 'तपाईंको बारेमा')
                : _tr('Save info', 'जानकारी राख्नुहोस्'),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLines: 3,
            maxLength: 600,
            decoration: InputDecoration(
              hintText: bucket == 'user'
                  ? _tr('e.g., I prefer short answers in Nepali', 'जस्तै: मलाई छोटो उत्तर मन पर्छ')
                  : _tr('e.g., I live in Lalitpur', 'जस्तै: म ललितपुरमा बस्छु'),
              errorText: error,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(_tr('Cancel', 'रद्द')),
            ),
            FilledButton(
              onPressed: () async {
                final text = controller.text.trim();
                if (text.isEmpty) return;
                final ok = await widget.memoryService.addEntry(bucket, text);
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.of(ctx).pop(true);
                } else {
                  setLocal(() {
                    error =
                        widget.memoryService.lastError ??
                        _tr('Could not save.', 'सुरक्षित गर्न सकिएन।');
                  });
                }
              },
              child: Text(_tr('Save', 'सुरक्षित')),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (saved == true && mounted) setState(() {});
  }

  Future<void> _confirmClearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfacePure,
        title: Text(_tr('Clear all saved info?', 'सबै सुरक्षित जानकारी मेटाउने?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(_tr('Cancel', 'रद्द')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.crimsonError,
            ),
            child: Text(_tr('Clear all', 'सबै मेटाउनुहोस्')),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await widget.memoryService.clearAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.memoryService.prefs;
    final userEntries = widget.memoryService.userEntries;
    final memEntries = widget.memoryService.memoryEntries;
    final lang = widget.isNepali ? 'NP' : 'EN';

    return Scaffold(
      key: const Key('memory_personalization_screen'),
      backgroundColor: AppColors.surfacePure,
      appBar: AppBar(
        backgroundColor: AppColors.surfacePure,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          _tr('Personalization', 'निजीकरण'),
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(
              _tr('Memory', 'मेमोरी'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
            ),
            value: !prefs.memoryPaused,
            onChanged: (enabled) => unawaited(
              widget.memoryService.updatePrefs(
                prefs.copyWith(memoryPaused: !enabled),
                language: lang,
              ),
            ),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(
              _tr('Suggested topics', 'सुझाव विषयहरू'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
            ),
            value: !prefs.hideSuggestedTopics,
            onChanged: (show) => unawaited(
              widget.memoryService.setHideSuggestedTopics(
                !show,
                language: lang,
              ),
            ),
          ),
          if (prefs.dismissedTopicKeys.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => unawaited(
                  widget.memoryService.restoreDismissedTopics(language: lang),
                ),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                ),
                child: Text(
                  _tr('Restore dismissed topics', 'हटाइएका विषय फिर्ता'),
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          _sectionLabel(_tr('Style', 'शैली')),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final opt in const [
                ('concise', 'Concise', 'छोटो'),
                ('balanced', 'Balanced', 'सन्तुलित'),
                ('detailed', 'Detailed', 'विस्तृत'),
              ])
                ChoiceChip(
                  showCheckmark: false,
                  selectedColor: AppColors.ink,
                  backgroundColor: AppColors.surfaceLow,
                  side: BorderSide.none,
                  label: Text(
                    _tr(opt.$2, opt.$3),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: prefs.responseStyle == opt.$1
                          ? AppColors.surfacePure
                          : AppColors.textPrimary,
                    ),
                  ),
                  selected: prefs.responseStyle == opt.$1,
                  onSelected: (_) => unawaited(
                    widget.memoryService.updatePrefs(
                      prefs.copyWith(responseStyle: opt.$1),
                      language: lang,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          _sectionLabel(_tr('Script', 'लिपि')),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final opt in const [
                ('auto', 'Auto'),
                ('EN', 'EN'),
                ('NP', 'नेपाली'),
                ('NEPGLISH', 'Nepglish'),
              ])
                ChoiceChip(
                  showCheckmark: false,
                  selectedColor: AppColors.ink,
                  backgroundColor: AppColors.surfaceLow,
                  side: BorderSide.none,
                  label: Text(
                    opt.$2,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: prefs.preferredScript == opt.$1
                          ? AppColors.surfacePure
                          : AppColors.textPrimary,
                    ),
                  ),
                  selected: prefs.preferredScript == opt.$1,
                  onSelected: (_) => unawaited(
                    widget.memoryService.updatePrefs(
                      prefs.copyWith(preferredScript: opt.$1),
                      language: lang,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 24),
          _bucketHeader(
            _tr('About you', 'तपाईंको बारेमा'),
            () => unawaited(_showAddDialog('user')),
          ),
          const SizedBox(height: 6),
          for (final entry in userEntries) _entryRow(entry),
          const SizedBox(height: 20),
          _bucketHeader(
            _tr('Saved info', 'सुरक्षित जानकारी'),
            () => unawaited(_showAddDialog('memory')),
          ),
          const SizedBox(height: 6),
          for (final entry in memEntries) _entryRow(entry),
          if (userEntries.isNotEmpty || memEntries.isNotEmpty) ...[
            const SizedBox(height: 28),
            Center(
              child: TextButton(
                onPressed: _confirmClearAll,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.crimsonError,
                ),
                child: Text(_tr('Clear all', 'सबै मेटाउनुहोस्')),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(14),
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
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _tr('App updates', 'एप अपडेट'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          Text(
                            _installedVersion.displayLabel,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      key: const Key('settings_check_updates_button'),
                      onPressed: _checkingUpdates
                          ? null
                          : () => unawaited(_checkUpdates()),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.primaryBlack,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: _checkingUpdates
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primaryBlack,
                              ),
                            )
                          : Text(_tr('Check', 'जाँच्नुहोस्')),
                    ),
                  ],
                ),
                if (_updateStatusMessage != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _updateStatusMessage!,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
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
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: AppColors.textSecondary,
      ),
    );
  }

  Widget _bucketHeader(String title, VoidCallback onAdd) {
    return Row(
      children: [
        Expanded(child: _sectionLabel(title)),
        IconButton(
          onPressed: onAdd,
          icon: const Icon(Icons.add_rounded, size: 20),
          tooltip: _tr('Add', 'थप्नुहोस्'),
        ),
      ],
    );
  }

  String _formatEntryDate(MemoryEntry entry) {
    if (entry.displayDate.isNotEmpty) {
      return entry.displayDate.replaceFirst('updated ', '');
    }
    final local = entry.updatedAt.toLocal();
    final mm = local.month.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    final base = '${local.year}-$mm-$dd';
    return entry.eventDate.isNotEmpty ? '$base • ${entry.eventDate}' : base;
  }

  Widget _entryRow(MemoryEntry entry) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.content,
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.4,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _formatEntryDate(entry),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                    if (entry.isPast)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.hairline,
                          borderRadius: BorderRadius.circular(9999),
                        ),
                        child: Text(
                          _tr('PAST', 'बितेको'),
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => unawaited(widget.memoryService.togglePin(entry)),
            icon: Icon(
              entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              size: 16,
              color: entry.pinned
                  ? AppColors.textPrimary
                  : AppColors.textMuted,
            ),
            tooltip: _tr('Pin', 'पिन'),
          ),
          IconButton(
            onPressed: () =>
                unawaited(widget.memoryService.deleteEntry(entry.id)),
            icon: const Icon(
              Icons.close_rounded,
              size: 17,
              color: AppColors.textSecondary,
            ),
            tooltip: _tr('Delete', 'मेटाउनुहोस्'),
          ),
        ],
      ),
    );
  }
}
