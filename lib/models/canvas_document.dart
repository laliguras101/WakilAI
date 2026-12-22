import 'package:flutter/foundation.dart';

/// Immutable version snapshot stored inside a [CanvasDocument] for undo/redo
/// and Gemini Canvas version history inspection.
@immutable
class CanvasVersion {
  final int version;
  final String title;
  final String contentMarkdown;
  final String note;
  final DateTime createdAt;

  const CanvasVersion({
    required this.version,
    required this.title,
    required this.contentMarkdown,
    required this.note,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'title': title,
    'contentMarkdown': contentMarkdown,
    'note': note,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory CanvasVersion.fromJson(Map<String, dynamic> json) {
    return CanvasVersion(
      version: (json['version'] is num) ? (json['version'] as num).toInt() : 1,
      title: (json['title'] ?? 'Untitled Document').toString(),
      contentMarkdown: (json['contentMarkdown'] ?? '').toString(),
      note: (json['note'] ?? 'Draft').toString(),
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString())?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}

/// Persistent Gemini Canvas-style legal document artifact.
@immutable
class CanvasDocument {
  final String id;
  final String title;
  final String docType;
  final String language;
  final String contentMarkdown;
  final String summary;
  final List<String> citations;
  final List<CanvasVersion> versions;
  final String chatId;
  final DateTime updatedAt;

  const CanvasDocument({
    required this.id,
    required this.title,
    required this.docType,
    required this.language,
    required this.contentMarkdown,
    this.summary = '',
    this.citations = const <String>[],
    this.versions = const <CanvasVersion>[],
    this.chatId = '',
    required this.updatedAt,
  });

  int get wordCount {
    final trimmed = contentMarkdown.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  String get displayType {
    final clean = docType.trim();
    if (clean.isEmpty) return 'Document';
    return clean[0].toUpperCase() + clean.substring(1).toLowerCase();
  }

  CanvasDocument copyWith({
    String? id,
    String? title,
    String? docType,
    String? language,
    String? contentMarkdown,
    String? summary,
    List<String>? citations,
    List<CanvasVersion>? versions,
    String? chatId,
    DateTime? updatedAt,
  }) {
    return CanvasDocument(
      id: id ?? this.id,
      title: title ?? this.title,
      docType: docType ?? this.docType,
      language: language ?? this.language,
      contentMarkdown: contentMarkdown ?? this.contentMarkdown,
      summary: summary ?? this.summary,
      citations: citations ?? this.citations,
      versions: versions ?? this.versions,
      chatId: chatId ?? this.chatId,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'docType': docType,
    'language': language,
    'contentMarkdown': contentMarkdown,
    'summary': summary,
    'citations': citations,
    'versions': versions.map((v) => v.toJson()).toList(),
    'chatId': chatId,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory CanvasDocument.fromJson(Map<String, dynamic> json) {
    final rawVersions = json['versions'];
    final parsedVersions = rawVersions is List
        ? rawVersions
              .whereType<Map>()
              .map((m) => CanvasVersion.fromJson(Map<String, dynamic>.from(m)))
              .toList(growable: false)
        : const <CanvasVersion>[];
    final rawCitations = json['citations'];
    return CanvasDocument(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? 'Untitled Document').toString(),
      docType: (json['docType'] ?? 'document').toString(),
      language: (json['language'] ?? 'EN').toString(),
      contentMarkdown: (json['contentMarkdown'] ?? '').toString(),
      summary: (json['summary'] ?? '').toString(),
      citations: rawCitations is List
          ? rawCitations.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      versions: parsedVersions,
      chatId: (json['chatId'] ?? '').toString(),
      updatedAt:
          DateTime.tryParse((json['updatedAt'] ?? '').toString())?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}

/// Structured result parsed from `/api/v1/documents/extract`.
@immutable
class DocumentExtractionResult {
  final String title;
  final String docType;
  final String language;
  final String summary;
  final String extractedMarkdown;
  final List<({String label, String value})> keyFields;
  final int pageCount;
  final bool usedMultimodalOcr;

  const DocumentExtractionResult({
    required this.title,
    required this.docType,
    required this.language,
    required this.summary,
    required this.extractedMarkdown,
    this.keyFields = const <({String label, String value})>[],
    this.pageCount = 1,
    this.usedMultimodalOcr = false,
  });

  factory DocumentExtractionResult.fromJson(Map<String, dynamic> json) {
    final fields = <({String label, String value})>[];
    final rawFields = json['key_fields'];
    if (rawFields is List) {
      for (final item in rawFields) {
        if (item is Map) {
          final label = (item['label'] ?? '').toString().trim();
          final value = (item['value'] ?? '').toString().trim();
          if (label.isNotEmpty && value.isNotEmpty) {
            fields.add((label: label, value: value));
          }
        }
      }
    }
    return DocumentExtractionResult(
      title: (json['title'] ?? 'Extracted Document').toString(),
      docType: (json['doc_type'] ?? 'document').toString(),
      language: (json['language'] ?? 'EN').toString(),
      summary: (json['summary'] ?? '').toString(),
      extractedMarkdown: (json['extracted_markdown'] ?? '').toString(),
      keyFields: fields,
      pageCount: (json['page_count'] is num)
          ? (json['page_count'] as num).toInt()
          : 1,
      usedMultimodalOcr: json['used_multimodal_ocr'] == true,
    );
  }
}

/// Parsed inline `<canvas-doc>` tag extracted from an assistant chat message.
@immutable
class ParsedCanvasMessage {
  final String surroundingText;
  final String? title;
  final String docType;
  final String? contentMarkdown;
  final bool isUnclosedStreaming;

  const ParsedCanvasMessage({
    required this.surroundingText,
    this.title,
    this.docType = 'document',
    this.contentMarkdown,
    this.isUnclosedStreaming = false,
  });

  bool get hasCanvas => title != null || contentMarkdown != null;
}

class CanvasDocParser {
  CanvasDocParser._();

  static final RegExp _closedTagRe = RegExp(
    r'<\s*canvas-doc\b([^>]*)>([\s\S]*?)</\s*canvas-doc\s*>',
    caseSensitive: false,
  );
  static final RegExp _openTagRe = RegExp(
    r'<\s*canvas-doc\b([^>]*)>([\s\S]*)$',
    caseSensitive: false,
  );
  static final RegExp _orphanCloseTagRe = RegExp(
    r'</\s*canvas-doc\s*>',
    caseSensitive: false,
  );
  static final RegExp _titleAttrRe = RegExp(
    r'''title\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final RegExp _typeAttrRe = RegExp(
    r'''type\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );

  static bool containsCanvasTag(String raw) {
    final lower = raw.toLowerCase();
    return lower.contains('<canvas-doc') || lower.contains('</canvas-doc');
  }

  static ParsedCanvasMessage parse(String raw) {
    final closed = _closedTagRe.firstMatch(raw);
    if (closed != null) {
      final attrs = closed.group(1) ?? '';
      final body = (closed.group(2) ?? '').trim();
      final title =
          _titleAttrRe.firstMatch(attrs)?.group(1)?.trim() ??
          _deriveHeading(body) ??
          'Drafted Document';
      final docType =
          _typeAttrRe.firstMatch(attrs)?.group(1)?.trim().toLowerCase() ??
          'document';
      final before = raw.substring(0, closed.start).trim();
      final after = raw
          .substring(closed.end)
          .replaceAll(_orphanCloseTagRe, '')
          .trim();
      final combined = <String>[
        if (before.isNotEmpty) before,
        if (after.isNotEmpty) after,
      ].join('\n\n');
      return ParsedCanvasMessage(
        surroundingText: combined,
        title: title,
        docType: docType,
        contentMarkdown: body,
      );
    }

    final open = _openTagRe.firstMatch(raw);
    if (open != null) {
      final attrs = open.group(1) ?? '';
      final body = (open.group(2) ?? '').trim();
      final title =
          _titleAttrRe.firstMatch(attrs)?.group(1)?.trim() ??
          _deriveHeading(body) ??
          'Drafting Document…';
      final docType =
          _typeAttrRe.firstMatch(attrs)?.group(1)?.trim().toLowerCase() ??
          'document';
      final before = raw.substring(0, open.start).trim();
      return ParsedCanvasMessage(
        surroundingText: before,
        title: title,
        docType: docType,
        contentMarkdown: body,
        isUnclosedStreaming: true,
      );
    }

    // Legacy recovery: if a persisted message lost its opening tag but kept
    // an orphaned `</canvas-doc>`, strip the raw XML tag so it never renders.
    if (_orphanCloseTagRe.hasMatch(raw)) {
      final cleaned = raw.replaceAll(_orphanCloseTagRe, '').trim();
      return ParsedCanvasMessage(surroundingText: cleaned);
    }

    return ParsedCanvasMessage(surroundingText: raw);
  }

  static String? _deriveHeading(String markdown) {
    for (final line in markdown.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('#')) {
        return trimmed.replaceFirst(RegExp(r'^#+\s*'), '').trim();
      }
    }
    return null;
  }
}
