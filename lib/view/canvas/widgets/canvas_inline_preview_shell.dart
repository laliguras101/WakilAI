import 'dart:async';

import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/canvas_document.dart';
import '../../../services/canvas_document_service.dart';
import 'canvas_header_bar.dart';

/// Standalone Gemini-style `<inline-preview>` Canvas shell (`US-37`).
///
/// Wires [CanvasHeaderBar] to a live [CanvasDocumentRecord] with:
/// - Debounced auto-save & version history push
/// - Undo / Redo stepping persisted via optional [CanvasDocumentService]
/// - `Edit` / `Preview` body switch
/// - `Export`, `Share`, `Fullscreen`, and `Close` callbacks with audit logging
///
/// Designed as a self-contained widget so existing screens remain completely
/// untouched until wired in by Sprint 6 `US-36`.
class CanvasInlinePreviewShell extends StatefulWidget {
  const CanvasInlinePreviewShell({
    super.key,
    required this.initialDocument,
    this.service,
    this.isNepali = false,
    this.autosaveDebounce = const Duration(milliseconds: 500),
    this.onDocumentChanged,
    this.onExport,
    this.onShare,
    this.onClose,
    this.previewBuilder,
  });

  final CanvasDocumentRecord initialDocument;
  final CanvasDocumentService? service;
  final bool isNepali;
  final Duration autosaveDebounce;
  final ValueChanged<CanvasDocumentRecord>? onDocumentChanged;
  final ValueChanged<CanvasDocumentRecord>? onExport;
  final ValueChanged<CanvasDocumentRecord>? onShare;
  final VoidCallback? onClose;
  final Widget Function(BuildContext context, CanvasDocumentRecord doc)?
      previewBuilder;

  @override
  State<CanvasInlinePreviewShell> createState() =>
      _CanvasInlinePreviewShellState();
}

class _CanvasInlinePreviewShellState extends State<CanvasInlinePreviewShell> {
  late CanvasDocumentRecord _document;
  late TextEditingController _editorController;
  Timer? _autosaveTimer;
  bool _suppressTextListener = false;

  @override
  void initState() {
    super.initState();
    _document = widget.initialDocument;
    _editorController = TextEditingController(text: _document.body);
  }

  @override
  void dispose() {
    _autosaveTimer?.cancel();
    _editorController.dispose();
    super.dispose();
  }

  void _syncEditorText(String value) {
    if (_editorController.text == value) return;
    _suppressTextListener = true;
    _editorController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _suppressTextListener = false;
  }

  void _handleBodyChanged(String nextText) {
    if (_suppressTextListener) return;
    _autosaveTimer?.cancel();
    setState(() {
      _document = _document.copyWith(
        body: nextText,
        saveStatus: CanvasSaveStatus.unsaved,
      );
    });
    _autosaveTimer = Timer(widget.autosaveDebounce, () {
      _commitRevision(
        title: _document.title,
        content: _editorController.text,
        summary: 'Auto-save edit',
      );
    });
  }

  Future<void> _commitRevision({
    required String title,
    required String content,
    required String summary,
  }) async {
    setState(() {
      _document = _document.copyWith(saveStatus: CanvasSaveStatus.saving);
    });
    CanvasDocumentRecord saved;
    if (widget.service != null) {
      saved = await widget.service!.pushRevision(
        _document,
        title: title,
        content: content,
        summary: summary,
      );
    } else {
      final now = DateTime.now().toUtc();
      saved = _document.copyWith(
        title: title,
        body: content,
        updatedAt: now,
        saveStatus: CanvasSaveStatus.saved,
        history: _document.history.pushRevision(
          title: title,
          content: content,
          savedAt: now,
          summary: summary,
        ),
      );
    }
    if (!mounted) return;
    setState(() => _document = saved);
    widget.onDocumentChanged?.call(saved);
  }

  Future<void> _handleUndo() async {
    _autosaveTimer?.cancel();
    if (!_document.canUndo) return;
    final restored = widget.service != null
        ? await widget.service!.undo(_document)
        : _document.copyWith(
            title: _document.history.undo().current.title,
            body: _document.history.undo().current.content,
            saveStatus: CanvasSaveStatus.saved,
            history: _document.history.undo(),
          );
    if (!mounted) return;
    setState(() => _document = restored);
    _syncEditorText(restored.body);
    widget.onDocumentChanged?.call(restored);
  }

  Future<void> _handleRedo() async {
    _autosaveTimer?.cancel();
    if (!_document.canRedo) return;
    final restored = widget.service != null
        ? await widget.service!.redo(_document)
        : _document.copyWith(
            title: _document.history.redo().current.title,
            body: _document.history.redo().current.content,
            saveStatus: CanvasSaveStatus.saved,
            history: _document.history.redo(),
          );
    if (!mounted) return;
    setState(() => _document = restored);
    _syncEditorText(restored.body);
    widget.onDocumentChanged?.call(restored);
  }

  void _handleViewModeChanged(CanvasViewMode mode) {
    if (mode == _document.viewMode) return;
    setState(() {
      _document = _document.copyWith(viewMode: mode);
    });
    widget.service?.recordHeaderAction(
      docId: _document.docId,
      action: CanvasHeaderAction.toggleViewMode,
      version: _document.version,
      detail: 'Switched to ${mode.wireValue}',
      userId: _document.userId,
    );
  }

  void _handleToggleFullscreen() {
    final next = !_document.isFullscreen;
    setState(() {
      _document = _document.copyWith(isFullscreen: next);
    });
    widget.service?.recordHeaderAction(
      docId: _document.docId,
      action: CanvasHeaderAction.toggleFullscreen,
      version: _document.version,
      detail: next ? 'Entered fullscreen' : 'Exited fullscreen',
      userId: _document.userId,
    );
  }

  void _handleExport() {
    widget.service?.recordHeaderAction(
      docId: _document.docId,
      action: CanvasHeaderAction.export,
      version: _document.version,
      userId: _document.userId,
    );
    widget.onExport?.call(_document);
  }

  void _handleShare() {
    widget.service?.recordHeaderAction(
      docId: _document.docId,
      action: CanvasHeaderAction.share,
      version: _document.version,
      userId: _document.userId,
    );
    widget.onShare?.call(_document);
  }

  void _handleClose() {
    _autosaveTimer?.cancel();
    widget.service?.recordHeaderAction(
      docId: _document.docId,
      action: CanvasHeaderAction.close,
      version: _document.version,
      userId: _document.userId,
    );
    widget.onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('canvas_inline_preview_shell'),
      decoration: BoxDecoration(
        color: AppColors.surfaceCanvas,
        borderRadius:
            _document.isFullscreen ? BorderRadius.zero : BorderRadius.circular(16),
        border: _document.isFullscreen
            ? null
            : Border.all(color: AppColors.surfaceHighest),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          CanvasHeaderBar(
            title: _document.title,
            version: _document.version,
            saveStatus: _document.saveStatus,
            viewMode: _document.viewMode,
            canUndo: _document.canUndo,
            canRedo: _document.canRedo,
            isFullscreen: _document.isFullscreen,
            isNepali: widget.isNepali,
            onTitleSubmitted: (nextTitle) => _commitRevision(
              title: nextTitle,
              content: _document.body,
              summary: 'Renamed draft',
            ),
            onUndo: _handleUndo,
            onRedo: _handleRedo,
            onViewModeChanged: _handleViewModeChanged,
            onExport: _handleExport,
            onShare: _handleShare,
            onToggleFullscreen: _handleToggleFullscreen,
            onClose: _handleClose,
          ),
          Expanded(
            child: _document.viewMode.isEdit
                ? _buildEditorPane()
                : _buildPreviewPane(context),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorPane() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
        key: const Key('canvas_inline_editor_field'),
        controller: _editorController,
        onChanged: _handleBodyChanged,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        style: const TextStyle(
          fontSize: 14,
          height: 1.6,
          color: AppColors.textPrimary,
        ),
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: widget.isNepali
              ? 'कानुनी मस्यौदा यहाँ लेख्नुहोस्...'
              : 'Draft legal clauses here...',
          hintStyle: const TextStyle(color: AppColors.textMuted),
        ),
      ),
    );
  }

  Widget _buildPreviewPane(BuildContext context) {
    if (widget.previewBuilder != null) {
      return widget.previewBuilder!(context, _document);
    }
    return SingleChildScrollView(
      key: const Key('canvas_inline_preview_pane'),
      padding: const EdgeInsets.all(20),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: AppColors.surfacePure,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.surfaceHighest),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_document.statuteBadge.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.surfaceHighest),
                ),
                child: Text(
                  _document.statuteBadge,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              _document.title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            if (_document.nepaliTitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _document.nepaliTitle,
                style: const TextStyle(
                  fontSize: 14,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            const Divider(height: 24, color: AppColors.surfaceHighest),
            SelectableText(
              _document.body.isEmpty
                  ? (widget.isNepali
                      ? 'पूर्वावलोकन गर्नको लागि मस्यौदा लेख्नुहोस्।'
                      : 'Add content in Edit mode to preview this legal draft.')
                  : _document.body,
              style: const TextStyle(
                fontSize: 14,
                height: 1.65,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
