import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Immutable chat thread metadata matching Firestore `ChatSession` blueprint.
@immutable
class ChatThread {
  final String id;
  final String userId;
  final String title;
  final String lastMessage;
  final bool pinned;
  final String language;
  final DateTime createdAt;
  final DateTime updatedAt;

  const ChatThread({
    required this.id,
    required this.userId,
    required this.title,
    required this.lastMessage,
    required this.pinned,
    required this.language,
    required this.createdAt,
    required this.updatedAt,
  });

  ChatThread copyWith({
    String? id,
    String? userId,
    String? title,
    String? lastMessage,
    bool? pinned,
    String? language,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ChatThread(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      title: title ?? this.title,
      lastMessage: lastMessage ?? this.lastMessage,
      pinned: pinned ?? this.pinned,
      language: language ?? this.language,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'userId': userId,
      'title': title,
      'lastMessage': lastMessage,
      'pinned': pinned,
      'language': ChatHistoryService.normalizeLanguageCode(language),
      'createdAt': createdAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  /// Exact 7-field Firestore create payload (NO `id` key) compliant with
  /// `firestore.rules` `isValidChatSession`.
  Map<String, dynamic> toFirestoreCreate({bool useServerTimestamp = true}) {
    return <String, dynamic>{
      'userId': ChatHistoryService.sanitizeId(userId),
      'title': ChatHistoryService.clampTitle(title),
      'lastMessage': ChatHistoryService.clampLastMessage(lastMessage),
      'pinned': pinned,
      'language': ChatHistoryService.normalizeLanguageCode(language),
      'createdAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(createdAt.toUtc()),
      'updatedAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(updatedAt.toUtc()),
    };
  }

  /// Partial Firestore update payload containing only `firestore.rules`
  /// allowed mutable `ChatSession` keys.
  Map<String, dynamic> toFirestoreUpdate({
    String? title,
    String? lastMessage,
    bool? pinned,
    String? language,
    bool useServerTimestamp = true,
  }) {
    final update = <String, dynamic>{
      'updatedAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(updatedAt.toUtc()),
    };
    if (title != null) {
      update['title'] = ChatHistoryService.clampTitle(title);
    }
    if (lastMessage != null) {
      update['lastMessage'] = ChatHistoryService.clampLastMessage(lastMessage);
    }
    if (pinned != null) {
      update['pinned'] = pinned;
    }
    if (language != null) {
      update['language'] = ChatHistoryService.normalizeLanguageCode(language);
    }
    return update;
  }

  factory ChatThread.fromJson(
    Map<String, dynamic> json, {
    String? idOverride,
  }) {
    final rawId = (idOverride ?? json['id'] as String? ?? '').trim();
    final safeId = ChatHistoryService.sanitizeId(
      rawId,
      fallback: 'chat_default',
    );
    final rawUid = (json['userId'] as String? ?? 'wakil_user').trim();
    return ChatThread(
      id: safeId,
      userId: ChatHistoryService.sanitizeId(rawUid),
      title: ChatHistoryService.clampTitle(json['title'] as String? ?? ''),
      lastMessage: ChatHistoryService.clampLastMessage(
        json['lastMessage'] as String? ?? '',
      ),
      pinned: json['pinned'] as bool? ?? false,
      language: ChatHistoryService.normalizeLanguageCode(
        json['language'] as String?,
      ),
      createdAt: ChatHistoryService.parseDateTime(json['createdAt']),
      updatedAt: ChatHistoryService.parseDateTime(json['updatedAt']),
    );
  }
}

/// Immutable chat message matching Firestore `ChatMessage` blueprint.
@immutable
class ChatMessage {
  final String id;
  final String userId;
  final String chatId;
  final String sender;
  final String content;
  final List<String> citations;
  final bool hasCanvasDoc;
  final String canvasDocId;
  final bool flagged;
  final DateTime createdAt;

  const ChatMessage({
    required this.id,
    required this.userId,
    required this.chatId,
    required this.sender,
    required this.content,
    required this.citations,
    required this.hasCanvasDoc,
    required this.canvasDocId,
    required this.flagged,
    required this.createdAt,
  });

  ChatMessage copyWith({
    String? id,
    String? userId,
    String? chatId,
    String? sender,
    String? content,
    List<String>? citations,
    bool? hasCanvasDoc,
    String? canvasDocId,
    bool? flagged,
    DateTime? createdAt,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      chatId: chatId ?? this.chatId,
      sender: sender ?? this.sender,
      content: content ?? this.content,
      citations: citations ?? this.citations,
      hasCanvasDoc: hasCanvasDoc ?? this.hasCanvasDoc,
      canvasDocId: canvasDocId ?? this.canvasDocId,
      flagged: flagged ?? this.flagged,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'userId': userId,
      'chatId': chatId,
      'sender': ChatHistoryService.normalizeSender(sender),
      'content': content,
      'citations': citations,
      'hasCanvasDoc': hasCanvasDoc,
      'canvasDocId': canvasDocId,
      'flagged': flagged,
      'createdAt': createdAt.toUtc().toIso8601String(),
    };
  }

  /// Exact 9-field Firestore create payload (NO `id`, NO `updatedAt`, NO
  /// `language`) compliant with `firestore.rules` `isValidChatMessage`.
  Map<String, dynamic> toFirestoreCreate({bool useServerTimestamp = true}) {
    final safeHasCanvas = hasCanvasDoc;
    final safeCanvasId = safeHasCanvas
        ? ChatHistoryService.clampCanvasDocId(canvasDocId)
        : '';
    return <String, dynamic>{
      'userId': ChatHistoryService.sanitizeId(userId),
      'chatId': ChatHistoryService.sanitizeId(chatId, fallback: 'chat_default'),
      'sender': ChatHistoryService.normalizeSender(sender),
      'content': ChatHistoryService.clampContent(content),
      'citations': ChatHistoryService.clampCitations(citations),
      'hasCanvasDoc': safeHasCanvas,
      'canvasDocId': safeCanvasId,
      'flagged': flagged,
      'createdAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(createdAt.toUtc()),
    };
  }

  /// Partial Firestore update payload containing only `firestore.rules`
  /// allowed mutable `ChatMessage` keys.
  Map<String, dynamic> toFirestoreUpdate({
    bool? flagged,
    bool? hasCanvasDoc,
    String? canvasDocId,
    String? content,
  }) {
    final update = <String, dynamic>{};
    if (flagged != null) {
      update['flagged'] = flagged;
    }
    if (hasCanvasDoc != null) {
      update['hasCanvasDoc'] = hasCanvasDoc;
    }
    if (canvasDocId != null) {
      update['canvasDocId'] = ChatHistoryService.clampCanvasDocId(canvasDocId);
    }
    if (content != null) {
      update['content'] = ChatHistoryService.clampContent(content);
    }
    return update;
  }

  factory ChatMessage.fromJson(
    Map<String, dynamic> json, {
    String? idOverride,
    String? chatIdOverride,
  }) {
    final rawId = (idOverride ?? json['id'] as String? ?? '').trim();
    final safeId = ChatHistoryService.sanitizeId(
      rawId,
      fallback: 'msg_default',
    );
    final rawChatId =
        (chatIdOverride ?? json['chatId'] as String? ?? 'chat_default').trim();
    final rawCitations = json['citations'];
    final parsedCitations = rawCitations is List
        ? rawCitations.map((item) => item.toString()).toList()
        : const <String>[];

    return ChatMessage(
      id: safeId,
      userId: ChatHistoryService.sanitizeId(
        json['userId'] as String? ?? 'wakil_user',
      ),
      chatId: ChatHistoryService.sanitizeId(
        rawChatId,
        fallback: 'chat_default',
      ),
      sender: ChatHistoryService.normalizeSender(json['sender'] as String?),
      content: ChatHistoryService.clampContent(json['content'] as String? ?? ''),
      citations: ChatHistoryService.clampCitations(parsedCitations),
      hasCanvasDoc: json['hasCanvasDoc'] as bool? ?? false,
      canvasDocId: ChatHistoryService.clampCanvasDocId(
        json['canvasDocId'] as String? ?? '',
      ),
      flagged: json['flagged'] as bool? ?? false,
      createdAt: ChatHistoryService.parseDateTime(json['createdAt']),
    );
  }
}

/// Result returned by [ChatHistoryService.appendTurn] and
/// [ChatHistoryService.submitQuery].
@immutable
class ChatTurnResult {
  final ChatThread thread;
  final ChatMessage userMessage;
  final ChatMessage assistantMessage;

  const ChatTurnResult({
    required this.thread,
    required this.userMessage,
    required this.assistantMessage,
  });
}
