import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/canvas_document.dart';

/// Gemini-style `<inline-preview>` Canvas Header bar (`US-37`).
///
/// Includes:
/// - Document title (tappable for inline rename) + version badge (`v1`, `v2`, ...)
/// - Auto-save indicator (`cloud_done` / saving / unsaved / offline)
/// - `Undo` and `Redo` revision controls
/// - `Edit / Preview` segmented toggle pill
/// - `Export`, `Share`, `Fullscreen`, and `Close` actions
///
/// On compact widths (`< 640dp`), secondary actions (`Export`, `Share`,
/// `Fullscreen`) collapse into an overflow menu so `Title`, `cloud_done`,
/// `Undo`, `Redo`, `Edit/Preview`, and `Close` remain accessible without overflow.
class CanvasHeaderBar extends StatefulWidget {
  const CanvasHeaderBar({
    super.key,
    required this.title,
    this.version = 1,
    this.saveStatus = CanvasSaveStatus.saved,
    this.viewMode = CanvasViewMode.edit,
    this.canUndo = false,
    this.canRedo = false,
    this.isFullscreen = false,
    this.isNepali = false,
    this.onTitleSubmitted,
    this.onUndo,
    this.onRedo,
    this.onViewModeChanged,
    this.onExport,
    this.onShare,
    this.onToggleFullscreen,
    this.onClose,
  });

  final String title;
  final int version;
  final CanvasSaveStatus saveStatus;
  final CanvasViewMode viewMode;
  final bool canUndo;
  final bool canRedo;
  final bool isFullscreen;
  final bool isNepali;
  final ValueChanged<String>? onTitleSubmitted;
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;
  final ValueChanged<CanvasViewMode>? onViewModeChanged;
  final VoidCallback? onExport;
  final VoidCallback? onShare;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onClose;

  @override
  State<CanvasHeaderBar> createState() => _CanvasHeaderBarState();
}

class _CanvasHeaderBarState extends State<CanvasHeaderBar> {
  bool _isRenaming = false;
  late TextEditingController _titleController;
  final FocusNode _titleFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.title);
    _titleFocusNode.addListener(_handleTitleFocusChange);
  }

  @override
  void didUpdateWidget(covariant CanvasHeaderBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isRenaming && oldWidget.title != widget.title) {
      _titleController.text = widget.title;
    }
  }

  @override
  void dispose() {
    _titleFocusNode.removeListener(_handleTitleFocusChange);
    _titleFocusNode.dispose();
    _titleController.dispose();
    super.dispose();
  }

  void _handleTitleFocusChange() {
    if (!_titleFocusNode.hasFocus && _isRenaming) {
      _commitRename();
    }
  }

  void _startRename() {
    if (widget.onTitleSubmitted == null) return;
    setState(() {
      _isRenaming = true;
      _titleController.text = widget.title;
      _titleController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _titleController.text.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _titleFocusNode.requestFocus();
    });
  }

  void _commitRename() {
    final cleaned = _titleController.text.trim();
    setState(() => _isRenaming = false);
    if (cleaned.isNotEmpty && cleaned != widget.title) {
      widget.onTitleSubmitted?.call(cleaned);
    } else {
      _titleController.text = widget.title;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('canvas_header_bar'),
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: AppColors.surfacePure,
        border: Border(
          bottom: BorderSide(color: AppColors.surfaceHighest, width: 1),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 640;
          final isVeryNarrow = constraints.maxWidth < 420;
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: isCompact ? 0 : 0),
            child: Row(
              children: [
                if (!isCompact) ...[
                  _buildDocumentIcon(),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: _buildTitleAndStatus(isCompact: isCompact),
                ),
                const SizedBox(width: 4),
                _buildUndoRedoButtons(isCompact: isCompact),
                const SizedBox(width: 2),
                _buildModeToggle(
                  isCompact: isCompact,
                  iconOnly: isVeryNarrow,
                ),
                if (isCompact)
                  _buildOverflowMenu()
                else ...[
                  const SizedBox(width: 4),
                  _buildActionIconButton(
                    buttonKey: const Key('canvas_header_export_button'),
                    icon: Icons.file_download_outlined,
                    tooltip: widget.isNepali ? 'निर्यात गर्नुहोस्' : 'Export',
                    onPressed: widget.onExport,
                  ),
                  _buildActionIconButton(
                    buttonKey: const Key('canvas_header_share_button'),
                    icon: Icons.share_outlined,
                    tooltip: widget.isNepali ? 'साझा गर्नुहोस्' : 'Share',
                    onPressed: widget.onShare,
                  ),
                  _buildActionIconButton(
                    buttonKey: const Key('canvas_header_fullscreen_button'),
                    icon: widget.isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    tooltip: widget.isFullscreen
                        ? (widget.isNepali ? 'पूर्ण स्क्रिन बन्द' : 'Exit fullscreen')
                        : (widget.isNepali ? 'पूर्ण स्क्रिन' : 'Fullscreen'),
                    onPressed: widget.onToggleFullscreen,
                  ),
                ],
                _buildActionIconButton(
                  buttonKey: const Key('canvas_header_close_button'),
                  icon: Icons.close_rounded,
                  tooltip: widget.isNepali ? 'बन्द गर्नुहोस्' : 'Close',
                  onPressed: widget.onClose,
                  isCompact: isCompact,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildDocumentIcon() {
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: const Icon(
        Icons.description_outlined,
        size: 16,
        color: AppColors.primaryBlack,
      ),
    );
  }

  Widget _buildTitleAndStatus({required bool isCompact}) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_isRenaming)
          SizedBox(
            height: 24,
            child: TextField(
              key: const Key('canvas_header_title_input'),
              controller: _titleController,
              focusNode: _titleFocusNode,
              onSubmitted: (_) => _commitRename(),
              textInputAction: TextInputAction.done,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
              decoration: const InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(6)),
                  borderSide: BorderSide(color: AppColors.outlineVariant),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(6)),
                  borderSide: BorderSide(color: AppColors.primaryBlack),
                ),
              ),
            ),
          )
        else
          InkWell(
            key: const Key('canvas_header_title_button'),
            onTap: widget.onTitleSubmitted != null ? _startRename : null,
            borderRadius: BorderRadius.circular(4),
            child: Text(
              widget.title.trim().isEmpty
                  ? (widget.isNepali ? 'शीर्षकविहीन मस्यौदा' : 'Untitled Draft')
                  : widget.title.trim(),
              key: const Key('canvas_header_title_text'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
                height: 1.2,
              ),
            ),
          ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildCloudStatusIcon(),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                widget.saveStatus.label(isNepali: widget.isNepali),
                key: const Key('canvas_header_save_status_text'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textMuted,
                  height: 1.1,
                ),
              ),
            ),
            if (!isCompact) ...[
              const SizedBox(width: 6),
              Container(
                key: const Key('canvas_header_version_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.surfaceHighest),
                ),
                child: Text(
                  'v${widget.version}',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildCloudStatusIcon() {
    switch (widget.saveStatus) {
      case CanvasSaveStatus.saved:
        return const Icon(
          Icons.cloud_done_outlined,
          key: Key('canvas_header_cloud_done_icon'),
          size: 13,
          color: AppColors.textSecondary,
        );
      case CanvasSaveStatus.saving:
        return const Icon(
          Icons.sync_rounded,
          key: Key('canvas_header_cloud_saving_icon'),
          size: 13,
          color: AppColors.textMuted,
        );
      case CanvasSaveStatus.unsaved:
        return const Icon(
          Icons.edit_note_rounded,
          key: Key('canvas_header_cloud_unsaved_icon'),
          size: 13,
          color: AppColors.textSecondary,
        );
      case CanvasSaveStatus.offline:
        return const Icon(
          Icons.cloud_off_outlined,
          key: Key('canvas_header_cloud_offline_icon'),
          size: 13,
          color: AppColors.crimsonError,
        );
    }
  }

  Widget _buildUndoRedoButtons({required bool isCompact}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildActionIconButton(
          buttonKey: const Key('canvas_header_undo_button'),
          icon: Icons.undo_rounded,
          tooltip: widget.isNepali ? 'पूर्ववत गर्नुहोस्' : 'Undo',
          onPressed: widget.canUndo ? widget.onUndo : null,
          isCompact: isCompact,
        ),
        _buildActionIconButton(
          buttonKey: const Key('canvas_header_redo_button'),
          icon: Icons.redo_rounded,
          tooltip: widget.isNepali ? 'पुनः गर्नुहोस्' : 'Redo',
          onPressed: widget.canRedo ? widget.onRedo : null,
          isCompact: isCompact,
        ),
      ],
    );
  }

  Widget _buildModeToggle({
    required bool isCompact,
    bool iconOnly = false,
  }) {
    if (isCompact) {
      final isPreview = widget.viewMode.isPreview;
      return InkWell(
        key: const Key('canvas_header_mode_toggle'),
        onTap: widget.onViewModeChanged == null
            ? null
            : () => widget.onViewModeChanged!(widget.viewMode.toggled),
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: iconOnly ? 7 : 8,
            vertical: 5,
          ),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.surfaceHighest),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isPreview ? Icons.edit_outlined : Icons.visibility_outlined,
                size: 14,
                color: AppColors.primaryBlack,
              ),
              if (!iconOnly) ...[
                const SizedBox(width: 4),
                Text(
                  isPreview
                      ? (widget.isNepali ? 'सम्पादन' : 'Edit')
                      : (widget.isNepali ? 'पूर्वावलोकन' : 'Preview'),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primaryBlack,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Container(
      key: const Key('canvas_header_mode_toggle'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainer,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildSegmentChip(
            chipKey: const Key('canvas_header_mode_edit'),
            icon: Icons.edit_outlined,
            label: widget.isNepali ? 'सम्पादन' : 'Edit',
            selected: widget.viewMode.isEdit,
            onTap: () => widget.onViewModeChanged?.call(CanvasViewMode.edit),
          ),
          _buildSegmentChip(
            chipKey: const Key('canvas_header_mode_preview'),
            icon: Icons.visibility_outlined,
            label: widget.isNepali ? 'पूर्वावलोकन' : 'Preview',
            selected: widget.viewMode.isPreview,
            onTap: () => widget.onViewModeChanged?.call(CanvasViewMode.preview),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentChip({
    required Key chipKey,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: chipKey,
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? AppColors.primaryBlack : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: selected ? AppColors.surfacePure : AppColors.textSecondary,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: selected ? AppColors.surfacePure : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverflowMenu() {
    return PopupMenuButton<CanvasHeaderAction>(
      key: const Key('canvas_header_overflow_menu'),
      tooltip: widget.isNepali ? 'थप विकल्प' : 'More actions',
      icon: const Icon(
        Icons.more_vert_rounded,
        size: 18,
        color: AppColors.textSecondary,
      ),
      color: AppColors.surfacePure,
      onSelected: (action) {
        switch (action) {
          case CanvasHeaderAction.export:
            widget.onExport?.call();
            break;
          case CanvasHeaderAction.share:
            widget.onShare?.call();
            break;
          case CanvasHeaderAction.toggleFullscreen:
            widget.onToggleFullscreen?.call();
            break;
          default:
            break;
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<CanvasHeaderAction>(
          value: CanvasHeaderAction.export,
          child: Row(
            children: [
              const Icon(Icons.file_download_outlined, size: 16),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.isNepali ? 'निर्यात गर्नुहोस्' : 'Export',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<CanvasHeaderAction>(
          value: CanvasHeaderAction.share,
          child: Row(
            children: [
              const Icon(Icons.share_outlined, size: 16),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.isNepali ? 'साझा गर्नुहोस्' : 'Share',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<CanvasHeaderAction>(
          value: CanvasHeaderAction.toggleFullscreen,
          child: Row(
            children: [
              Icon(
                widget.isFullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                size: 16,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.isFullscreen
                      ? (widget.isNepali
                          ? 'पूर्ण स्क्रिन बन्द'
                          : 'Exit fullscreen')
                      : (widget.isNepali ? 'पूर्ण स्क्रिन' : 'Fullscreen'),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionIconButton({
    required Key buttonKey,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool isCompact = false,
  }) {
    return IconButton(
      key: buttonKey,
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(
        minWidth: isCompact ? 28 : 32,
        minHeight: isCompact ? 28 : 32,
      ),
      icon: Icon(
        icon,
        size: 18,
        color: onPressed != null
            ? AppColors.textPrimary
            : AppColors.outlineVariant,
      ),
    );
  }
}
