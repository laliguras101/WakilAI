import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/app_colors.dart';
import '../../models/canvas_document.dart';
import '../../services/canvas_service.dart';
import '../../services/gemini_live_service.dart';
import '../../services/interaction_feedback.dart';
import '../chat/widgets/legal_markdown_view.dart';
import '../widgets/bouncy_press.dart';

/// Exact Gemini Canvas-style full-screen document editor & previewer.
///
/// Features:
/// - Editable document title, version undo/redo stack, version history sheet
/// - Instant Preview (`LegalMarkdownView`) <-> live Edit (`TextField`) toggle
/// - Floating bottom Canvas prompt bar with quick-polish pills (Shorter,
///   Longer, Formal, Plain, Nepali, English, Review clauses, Add citations)
/// - Native Android Share & Print/Export PDF (via `live_audio` MethodChannel)
class CanvasDocumentScreen extends StatefulWidget {
  final CanvasDocument initialDocument;
  final CanvasService canvasService;
  final String userId;
  final bool isNepali;
  final ValueChanged<CanvasDocument>? onDocumentChanged;

  const CanvasDocumentScreen({
    super.key,
    required this.initialDocument,
    required this.canvasService,
    required this.userId,
    this.isNepali = false,
    this.onDocumentChanged,
  });

  @override
  State<CanvasDocumentScreen> createState() => _CanvasDocumentScreenState();
}

class _CanvasDocumentScreenState extends State<CanvasDocumentScreen> {
  late CanvasDocument _doc;
  late TextEditingController _editorController;
  late TextEditingController _promptController;
  final List<CanvasDocument> _undoStack = <CanvasDocument>[];
  final List<CanvasDocument> _redoStack = <CanvasDocument>[];
  bool _isEditing = false;
  bool _isApplying = false;
  bool _hasUnsavedEdits = false;
  String? _lastChangeSummary;
  String? _errorText;
  Timer? _autosaveTimer;

  String _tr(String en, String np) => widget.isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDocument;
    if (_doc.versions.isEmpty) {
      _doc = _doc.copyWith(
        versions: <CanvasVersion>[
          CanvasVersion(
            version: 1,
            title: _doc.title,
            contentMarkdown: _doc.contentMarkdown,
            note: 'Initial draft',
            createdAt: _doc.updatedAt,
          ),
        ],
      );
    }
    _editorController = TextEditingController(text: _doc.contentMarkdown);
    _promptController = TextEditingController();
    _editorController.addListener(_onManualEdit);
  }

  @override
  void dispose() {
    _autosaveTimer?.cancel();
    _editorController.removeListener(_onManualEdit);
    _editorController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  void _onManualEdit() {
    if (!_isEditing) return;
    final nextText = _editorController.text;
    if (nextText == _doc.contentMarkdown) return;
    setState(() {
      _hasUnsavedEdits = true;
    });
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_commitManualEdit());
    });
  }

  Future<void> _commitManualEdit() async {
    final text = _editorController.text;
    if (text == _doc.contentMarkdown) return;
    _undoStack.add(_doc);
    _redoStack.clear();
    final now = DateTime.now().toUtc();
    final nextDoc = _doc.copyWith(contentMarkdown: text, updatedAt: now);
    setState(() {
      _doc = nextDoc;
      _hasUnsavedEdits = false;
    });
    await widget.canvasService.saveDocument(widget.userId, nextDoc);
    widget.onDocumentChanged?.call(nextDoc);
  }

  Future<void> _toggleEditMode() async {
    InteractionFeedback.tap();
    if (_isEditing) {
      _autosaveTimer?.cancel();
      await _commitManualEdit();
    } else {
      _editorController.text = _doc.contentMarkdown;
    }
    if (mounted) {
      setState(() => _isEditing = !_isEditing);
    }
  }

  Future<void> _renameDocument() async {
    final ctrl = TextEditingController(text: _doc.title);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        backgroundColor: AppColors.surfacePure,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text(
          _tr('Rename document', 'कागजातको नाम बदल्नुहोस्'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: _tr('Document title', 'कागजातको शीर्षक'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(_tr('Cancel', 'रद्द')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.ink,
              shape: const StadiumBorder(),
            ),
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(_tr('Save', 'सुरक्षित')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (next == null || next.isEmpty || next == _doc.title) return;
    _undoStack.add(_doc);
    _redoStack.clear();
    final updated = _doc.copyWith(title: next, updatedAt: DateTime.now().toUtc());
    setState(() => _doc = updated);
    await widget.canvasService.saveDocument(widget.userId, updated);
    widget.onDocumentChanged?.call(updated);
  }

  Future<void> _runAiEdit({String instruction = '', String? quickAction}) async {
    if (_isApplying) return;
    if (_isEditing) {
      _autosaveTimer?.cancel();
      await _commitManualEdit();
    }
    final cleanInstr = instruction.trim();
    if (cleanInstr.isEmpty && (quickAction == null || quickAction.isEmpty)) {
      return;
    }
    InteractionFeedback.send();
    setState(() {
      _isApplying = true;
      _errorText = null;
      _lastChangeSummary = null;
    });
    _promptController.clear();
    try {
      final result = await widget.canvasService.editDocument(
        userId: widget.userId,
        current: _doc,
        instruction: cleanInstr,
        quickAction: quickAction,
      );
      if (!mounted) return;
      _undoStack.add(_doc);
      _redoStack.clear();
      setState(() {
        _doc = result.doc;
        _editorController.text = result.doc.contentMarkdown;
        _lastChangeSummary = result.changeSummary;
        _isApplying = false;
      });
      widget.onDocumentChanged?.call(result.doc);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isApplying = false;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    InteractionFeedback.tap();
    _redoStack.add(_doc);
    final prev = _undoStack.removeLast();
    setState(() {
      _doc = prev;
      _editorController.text = prev.contentMarkdown;
      _lastChangeSummary = _tr('Reverted change', 'परिवर्तन पूर्ववत');
    });
    unawaited(widget.canvasService.saveDocument(widget.userId, prev));
    widget.onDocumentChanged?.call(prev);
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    InteractionFeedback.tap();
    _undoStack.add(_doc);
    final next = _redoStack.removeLast();
    setState(() {
      _doc = next;
      _editorController.text = next.contentMarkdown;
      _lastChangeSummary = _tr('Restored change', 'परिवर्तन पुनःस्थापित');
    });
    unawaited(widget.canvasService.saveDocument(widget.userId, next));
    widget.onDocumentChanged?.call(next);
  }

  void _showHistorySheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        final versions = _doc.versions.reversed.toList(growable: false);
        return SafeArea(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            itemCount: versions.length,
            separatorBuilder: (_, _) =>
                const Divider(color: AppColors.hairline, height: 1),
            itemBuilder: (_, idx) {
              final v = versions[idx];
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(vertical: 4),
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: AppColors.surfaceLow,
                  child: Text(
                    'v${v.version}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                title: Text(
                  v.note,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                subtitle: Text(
                  '${v.title} · ${_formatTime(v.createdAt)}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
                trailing: idx == 0
                    ? Text(
                        _tr('Current', 'हाल'),
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                        ),
                      )
                    : TextButton(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          _undoStack.add(_doc);
                          _redoStack.clear();
                          final restored = _doc.copyWith(
                            title: v.title,
                            contentMarkdown: v.contentMarkdown,
                            updatedAt: DateTime.now().toUtc(),
                          );
                          setState(() {
                            _doc = restored;
                            _editorController.text = restored.contentMarkdown;
                            _lastChangeSummary =
                                'Restored version v${v.version}';
                          });
                          unawaited(
                            widget.canvasService.saveDocument(
                              widget.userId,
                              restored,
                            ),
                          );
                          widget.onDocumentChanged?.call(restored);
                        },
                        child: Text(_tr('Restore', 'फर्काउनुहोस्')),
                      ),
              );
            },
          ),
        );
      },
    );
  }

  String _formatTime(DateTime dt) {
    final l = dt.toLocal();
    final hh = l.hour.toString().padLeft(2, '0');
    final mm = l.minute.toString().padLeft(2, '0');
    return '${l.month}/${l.day} $hh:$mm';
  }

  String _markdownToPlainText(String md) {
    return md
        .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
        .replaceAll(RegExp(r'\*\*(.+?)\*\*'), r'$1')
        .replaceAll(RegExp(r'(?<!\*)\*([^\s*]+)\*(?!\*)'), r'$1')
        .replaceAll(RegExp(r'`([^`]+)`'), r'$1')
        .trim();
  }

  String _markdownToPrintableHtml(String title, String md) {
    final esc = const HtmlEscape();
    final buf = StringBuffer()
      ..writeln('<!doctype html><html><head><meta charset="utf-8">')
      ..writeln('<style>')
      ..writeln(
        'body{font-family:Georgia,"Noto Sans Devanagari",sans-serif;color:#111;max-width:740px;margin:28px auto;padding:0 24px;line-height:1.6;font-size:13.5px;}'
        'h1{font-size:21px;margin:0 0 12px;border-bottom:1px solid #ddd;padding-bottom:8px;}'
        'h2{font-size:16px;margin:20px 0 8px;}'
        'h3{font-size:14px;margin:14px 0 6px;}'
        'p{margin:8px 0;}ul,ol{margin:6px 0 10px 22px;}li{margin:4px 0;}'
        'blockquote{border-left:3px solid #888;padding:4px 12px;color:#333;background:#f7f7f9;margin:10px 0;}'
        'table{border-collapse:collapse;width:100%;margin:12px 0;font-size:12.5px;}'
        'th,td{border:1px solid #ccc;padding:6px 8px;text-align:left;}'
        'th{background:#f2f3f5;}'
        '.footer{margin-top:28px;font-size:11px;color:#666;border-top:1px solid #e5e7eb;padding-top:8px;}',
      )
      ..writeln('</style></head><body>');

    String inlineFmt(String raw) {
      var s = esc.convert(raw);
      s = s.replaceAllMapped(
        RegExp(r'\*\*(.+?)\*\*'),
        (m) => '<strong>${m.group(1)}</strong>',
      );
      s = s.replaceAllMapped(
        RegExp(r'(?<!\*)\*([^*]+)\*(?!\*)'),
        (m) => '<em>${m.group(1)}</em>',
      );
      s = s.replaceAllMapped(
        RegExp(r'`([^`]+)`'),
        (m) => '<code>${m.group(1)}</code>',
      );
      return s;
    }

    var inList = false;
    for (final line in md.replaceAll('\r\n', '\n').split('\n')) {
      final t = line.trim();
      if (t.isEmpty) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        continue;
      }
      if (t.startsWith('### ')) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<h3>${inlineFmt(t.substring(4))}</h3>');
      } else if (t.startsWith('## ')) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<h2>${inlineFmt(t.substring(3))}</h2>');
      } else if (t.startsWith('# ')) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<h1>${inlineFmt(t.substring(2))}</h1>');
      } else if (t.startsWith('> ')) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<blockquote>${inlineFmt(t.substring(2))}</blockquote>');
      } else if (t.startsWith('- ') || t.startsWith('* ')) {
        if (!inList) {
          buf.writeln('<ul>');
          inList = true;
        }
        buf.writeln('<li>${inlineFmt(t.substring(2))}</li>');
      } else if (RegExp(r'^-{3,}$').hasMatch(t)) {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<hr>');
      } else {
        if (inList) {
          buf.writeln('</ul>');
          inList = false;
        }
        buf.writeln('<p>${inlineFmt(t)}</p>');
      }
    }
    if (inList) buf.writeln('</ul>');
    buf.writeln(
      '<div class="footer">Generated with Wakil Canvas — Verify before formal legal filing.</div></body></html>',
    );
    return buf.toString();
  }

  Future<void> _exportAction(String action) async {
    InteractionFeedback.tap();
    final messenger = ScaffoldMessenger.of(context);
    switch (action) {
      case 'copy_md':
        await Clipboard.setData(ClipboardData(text: _doc.contentMarkdown));
        messenger.showSnackBar(
          SnackBar(content: Text(_tr('Markdown copied', 'मार्कडाउन कपी भयो'))),
        );
        break;
      case 'copy_text':
        await Clipboard.setData(
          ClipboardData(text: _markdownToPlainText(_doc.contentMarkdown)),
        );
        messenger.showSnackBar(
          SnackBar(content: Text(_tr('Text copied', 'पाठ कपी भयो'))),
        );
        break;
      case 'share':
        try {
          await GeminiLiveService.audioChannel.invokeMethod<void>('shareText', {
            'title': _doc.title,
            'text': _markdownToPlainText(_doc.contentMarkdown),
          });
        } catch (_) {
          await Clipboard.setData(
            ClipboardData(text: _markdownToPlainText(_doc.contentMarkdown)),
          );
          messenger.showSnackBar(
            SnackBar(content: Text(_tr('Copied to clipboard', 'क्लिपबोर्डमा कपी भयो'))),
          );
        }
        break;
      case 'pdf':
        try {
          await GeminiLiveService.audioChannel.invokeMethod<void>('printHtml', {
            'title': _doc.title,
            'html': _markdownToPrintableHtml(
              _doc.title,
              _doc.contentMarkdown,
            ),
          });
        } catch (_) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                _tr(
                  'PDF export requires Android print service.',
                  'PDF निर्यात Android प्रिन्ट सेवा चाहिन्छ।',
                ),
              ),
            ),
          );
        }
        break;
    }
  }

  void _showExportMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.picture_as_pdf_outlined),
                title: Text(_tr('Export / Print PDF', 'PDF निर्यात / प्रिन्ट')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_exportAction('pdf'));
                },
              ),
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: Text(_tr('Share document', 'कागजात सेयर')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_exportAction('share'));
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: Text(_tr('Copy plain text', 'सादा पाठ कपी')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_exportAction('copy_text'));
                },
              ),
              ListTile(
                leading: const Icon(Icons.code_rounded),
                title: Text(_tr('Copy Markdown', 'मार्कडाउन कपी')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_exportAction('copy_md'));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final quickActions = <(String, String)>[
      ('shorter', _tr('Shorter', 'छोटो')),
      ('longer', _tr('Longer', 'विस्तृत')),
      ('formal', _tr('Formal', 'औपचारिक')),
      ('plain', _tr('Plain', 'सरल')),
      ('review_clauses', _tr('Review', 'जाँच')),
      ('add_citations', _tr('Cite law', 'ऐन उद्धरण')),
      ('translate_np', 'नेपाली'),
      ('translate_en', 'English'),
    ];

    return Scaffold(
      key: const Key('canvas_document_screen'),
      backgroundColor: AppColors.surfacePure,
      appBar: AppBar(
        backgroundColor: AppColors.surfacePure,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: AppColors.textPrimary),
          onPressed: () async {
            if (_isEditing) {
              _autosaveTimer?.cancel();
              await _commitManualEdit();
            }
            if (context.mounted) Navigator.of(context).pop(_doc);
          },
        ),
        title: GestureDetector(
          onTap: () => unawaited(_renameDocument()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _doc.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                _hasUnsavedEdits
                    ? _tr('Saving…', 'सुरक्षित हुँदै…')
                    : '${_doc.displayType} · ${_doc.wordCount} ${_tr('words', 'शब्द')} · v${_doc.versions.isEmpty ? 1 : _doc.versions.last.version}',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w400,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: _tr('Undo', 'पूर्ववत'),
            onPressed: _undoStack.isEmpty ? null : _undo,
            icon: const Icon(Icons.undo_rounded, size: 20),
          ),
          IconButton(
            tooltip: _tr('Redo', 'पुनः'),
            onPressed: _redoStack.isEmpty ? null : _redo,
            icon: const Icon(Icons.redo_rounded, size: 20),
          ),
          IconButton(
            tooltip: _tr('History', 'इतिहास'),
            onPressed: _showHistorySheet,
            icon: const Icon(Icons.history_rounded, size: 20),
          ),
          IconButton(
            key: const Key('canvas_mode_toggle_button'),
            tooltip: _isEditing
                ? _tr('Preview', 'पूर्वावलोकन')
                : _tr('Edit', 'सम्पादन'),
            onPressed: () => unawaited(_toggleEditMode()),
            icon: Icon(
              _isEditing ? Icons.visibility_outlined : Icons.edit_outlined,
              size: 20,
            ),
          ),
          IconButton(
            key: const Key('canvas_export_button'),
            tooltip: _tr('Export', 'निर्यात'),
            onPressed: _showExportMenu,
            icon: const Icon(Icons.ios_share_rounded, size: 20),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            const Divider(color: AppColors.hairline, height: 1),
            if (_isApplying)
              const LinearProgressIndicator(
                minHeight: 2,
                color: AppColors.ink,
                backgroundColor: AppColors.surfaceLow,
              ),
            if (_lastChangeSummary != null && !_isApplying)
              Container(
                width: double.infinity,
                color: const Color(0xFFF3F5F8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 7,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_outline_rounded,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _lastChangeSummary!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    if (_undoStack.isNotEmpty)
                      GestureDetector(
                        onTap: _undo,
                        child: Text(
                          _tr('Undo', 'पूर्ववत'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (_errorText != null)
              Container(
                width: double.infinity,
                color: AppColors.errorContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                child: Text(
                  _errorText!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.onErrorContainer,
                  ),
                ),
              ),
            Expanded(
              child: _isEditing
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: TextField(
                            key: const Key('canvas_editor_textfield'),
                            controller: _editorController,
                            maxLines: null,
                            expands: true,
                            textAlignVertical: TextAlignVertical.top,
                            style: const TextStyle(
                              fontSize: 15,
                              height: 1.62,
                              color: AppColors.textPrimary,
                            ),
                            decoration: InputDecoration(
                              hintText: _tr(
                                'Write or edit your document…',
                                'कागजात लेख्नुहोस् वा सम्पादन गर्नुहोस्…',
                              ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                            ),
                          ),
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 20, 22, 32),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: LegalMarkdownView(
                            markdown: _doc.contentMarkdown,
                            selectable: true,
                            baseStyle: const TextStyle(
                              fontSize: 15.5,
                              height: 1.66,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            // Gemini Canvas floating edit dock
            Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
              decoration: const BoxDecoration(
                color: AppColors.surfacePure,
                border: Border(
                  top: BorderSide(color: AppColors.hairline, width: 0.8),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 34,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: quickActions.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (_, idx) {
                        final (actionKey, label) = quickActions[idx];
                        return BouncyPress(
                          child: ActionChip(
                            label: Text(
                              label,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            backgroundColor: AppColors.surfaceLow,
                            side: const BorderSide(
                              color: AppColors.hairline,
                              width: 0.7,
                            ),
                            shape: const StadiumBorder(),
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            onPressed: _isApplying
                                ? null
                                : () => unawaited(
                                    _runAiEdit(quickAction: actionKey),
                                  ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(9999),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('canvas_prompt_input'),
                            controller: _promptController,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (val) =>
                                unawaited(_runAiEdit(instruction: val)),
                            style: const TextStyle(fontSize: 14.5),
                            decoration: InputDecoration(
                              hintText: _tr(
                                'Ask Wakil to edit…',
                                'सम्पादन गर्न वकिललाई भन्नुहोस्…',
                              ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Material(
                          color: _isApplying
                              ? AppColors.surfaceHighest
                              : AppColors.ink,
                          shape: const CircleBorder(),
                          child: InkWell(
                            key: const Key('canvas_prompt_send_button'),
                            customBorder: const CircleBorder(),
                            onTap: _isApplying
                                ? null
                                : () => unawaited(
                                    _runAiEdit(
                                      instruction: _promptController.text,
                                    ),
                                  ),
                            child: SizedBox(
                              width: 36,
                              height: 36,
                              child: _isApplying
                                  ? const Padding(
                                      padding: EdgeInsets.all(10),
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AppColors.textPrimary,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.arrow_upward_rounded,
                                      size: 18,
                                      color: AppColors.surfacePure,
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
