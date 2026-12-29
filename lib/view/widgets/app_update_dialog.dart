import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/app_colors.dart';
import '../../services/app_update_service.dart';

/// Shows the monochrome in-app APK updater dialog.
Future<void> showAppUpdateDialog(
  BuildContext context,
  AppUpdateInfo info, {
  AppUpdateService? service,
}) {
  final svc = service ?? AppUpdateService();
  return showDialog<void>(
    context: context,
    barrierDismissible: !info.mandatory,
    builder: (_) => _AppUpdateDialog(info: info, service: svc),
  );
}

enum _UpdatePhase {
  ready,
  downloading,
  permissionRequired,
  installing,
  error,
}

class _AppUpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;
  final AppUpdateService service;

  const _AppUpdateDialog({
    required this.info,
    required this.service,
  });

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  _UpdatePhase _phase = _UpdatePhase.ready;
  AppUpdateProgress? _progress;
  String? _downloadedFileName;
  String _downloadedSha = '';
  String? _errorText;

  Future<void> _startUpdate() async {
    setState(() {
      _phase = _UpdatePhase.downloading;
      _progress = null;
      _errorText = null;
    });
    try {
      final result = await widget.service.downloadAndInstall(
        widget.info,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      _downloadedFileName = result.fileName;
      _downloadedSha = result.sha256;
      if (result.status == AppUpdateInstallStatus.permissionRequired) {
        setState(() => _phase = _UpdatePhase.permissionRequired);
      } else if (result.status == AppUpdateInstallStatus.installing) {
        setState(() => _phase = _UpdatePhase.installing);
      } else {
        setState(() {
          _phase = _UpdatePhase.error;
          _errorText = 'In-app APK installation is supported on Android only.';
        });
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _errorText = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : 'Update download failed. Please try again.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _errorText = e.toString().replaceFirst('Bad state: ', '').trim();
      });
    }
  }

  Future<void> _installCached() async {
    final fileName = _downloadedFileName ?? widget.info.fileName;
    if (fileName.isEmpty) {
      await _startUpdate();
      return;
    }
    setState(() => _errorText = null);
    try {
      final res = await widget.service.installCachedApk(
        fileName: fileName,
        sha256: _downloadedSha.isNotEmpty ? _downloadedSha : widget.info.sha256,
      );
      if (!mounted) return;
      if (res.status == AppUpdateInstallStatus.permissionRequired) {
        setState(() => _phase = _UpdatePhase.permissionRequired);
      } else {
        setState(() => _phase = _UpdatePhase.installing);
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _errorText = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : 'Could not open Android installer.';
      });
    }
  }

  Future<void> _handleLater() async {
    if (widget.info.versionCode > 0) {
      await widget.service.dismissVersion(widget.info.versionCode);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final busy = _phase == _UpdatePhase.downloading;
    final sizeText = info.formattedSize;

    return PopScope(
      canPop: !info.mandatory && !busy,
      child: AlertDialog(
        key: const Key('app_update_dialog'),
        backgroundColor: AppColors.surfacePure,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.hairline),
        ),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.hairline),
              ),
              child: const Icon(
                Icons.system_update_rounded,
                size: 20,
                color: AppColors.primaryBlack,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Update available',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'v${info.versionName} (${info.versionCode})'
                    '${sizeText.isNotEmpty ? ' • $sizeText' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (info.mandatory) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryBlack,
                      borderRadius: BorderRadius.circular(9999),
                    ),
                    child: const Text(
                      'Required update',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.surfacePure,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  'Installed: ${info.currentVersion.displayLabel}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
                if (info.releaseNotes.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Text(
                      info.releaseNotes,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
                if (info.sha256.isNotEmpty && _phase == _UpdatePhase.ready) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_user_outlined,
                        size: 14,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'SHA-256 verified via ${info.source == 'backend' ? 'Wakil backend' : 'HTTPS release'}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (_phase == _UpdatePhase.downloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: _progress?.fraction,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(9999),
                    backgroundColor: AppColors.surfaceLow,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppColors.primaryBlack,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _progressLabel(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
                if (_phase == _UpdatePhase.permissionRequired) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: const Text(
                      'Download verified. Allow "Install unknown apps" for Wakil in Settings, then return and tap Install Now.',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.38,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
                if (_phase == _UpdatePhase.installing) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Opening Android installer…',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
                if (_phase == _UpdatePhase.error && _errorText != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.crimsonError.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppColors.crimsonError.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _errorText!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.crimsonError,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (!info.mandatory && !busy)
            TextButton(
              key: const Key('app_update_later_button'),
              onPressed: () => unawaited(_handleLater()),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textMuted,
              ),
              child: Text(
                _phase == _UpdatePhase.installing ? 'Close' : 'Later',
              ),
            ),
          if (_phase == _UpdatePhase.permissionRequired) ...[
            OutlinedButton(
              onPressed: () => unawaited(
                widget.service.openInstallPermissionSettings(),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primaryBlack,
                side: const BorderSide(color: AppColors.hairline),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9999),
                ),
              ),
              child: const Text('Settings'),
            ),
            FilledButton(
              key: const Key('app_update_install_now_button'),
              onPressed: () => unawaited(_installCached()),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primaryBlack,
                foregroundColor: AppColors.surfacePure,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9999),
                ),
              ),
              child: const Text('Install Now'),
            ),
          ] else if (_phase != _UpdatePhase.downloading &&
              _phase != _UpdatePhase.installing)
            FilledButton(
              key: const Key('app_update_confirm_button'),
              onPressed: () => unawaited(_startUpdate()),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primaryBlack,
                foregroundColor: AppColors.surfacePure,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9999),
                ),
              ),
              child: Text(
                _phase == _UpdatePhase.error ? 'Retry' : 'Update Now',
              ),
            ),
        ],
      ),
    );
  }

  String _progressLabel() {
    final p = _progress;
    if (p == null) return 'Downloading update…';
    final recMb = (p.receivedBytes / (1024 * 1024)).toStringAsFixed(1);
    if (p.totalBytes > 0) {
      final totMb = (p.totalBytes / (1024 * 1024)).toStringAsFixed(1);
      final pct = ((p.fraction ?? 0) * 100).round();
      return '$pct% • $recMb / $totMb MB';
    }
    return 'Downloaded $recMb MB…';
  }
}
