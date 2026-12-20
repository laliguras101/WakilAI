import 'package:flutter/foundation.dart';

/// Display mode for the Gemini-style `<inline-preview>` Canvas (`US-37`).
enum CanvasViewMode {
  edit('edit'),
  preview('preview');

  const CanvasViewMode(this.wireValue);

  final String wireValue;

  bool get isEdit => this == CanvasViewMode.edit;
  bool get isPreview => this == CanvasViewMode.preview;

  CanvasViewMode get toggled =>
      this == CanvasViewMode.edit ? CanvasViewMode.preview : CanvasViewMode.edit;

  static CanvasViewMode fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return normalized == 'preview'
        ? CanvasViewMode.preview
        : CanvasViewMode.edit;
  }
}

/// Auto-save synchronization state shown beside the Canvas title (`US-37`).
enum CanvasSaveStatus {
  saved('saved'),
  saving('saving'),
  unsaved('unsaved'),
  offline('offline');

  const CanvasSaveStatus(this.wireValue);

  final String wireValue;

  static CanvasSaveStatus fromWire(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'saving':
        return CanvasSaveStatus.saving;
      case 'unsaved':
        return CanvasSaveStatus.unsaved;
      case 'offline':
        return CanvasSaveStatus.offline;
      default:
        return CanvasSaveStatus.saved;
    }
  }

  /// Localized short status label shown in the `<inline-preview>` header.
  String label({required bool isNepali}) {
    switch (this) {
      case CanvasSaveStatus.saved:
        return isNepali ? 'सेभ भयो' : 'Saved';
      case CanvasSaveStatus.saving:
        return isNepali ? 'सेभ हुँदैछ...' : 'Saving...';
      case CanvasSaveStatus.unsaved:
        return isNepali ? 'सेभ भएको छैन' : 'Unsaved';
      case CanvasSaveStatus.offline:
        return isNepali ? 'अफलाइन सेभ' : 'Saved offline';
    }
  }
}

/// Action types emitted and audited by the `US-37` Canvas Header bar.
enum CanvasHeaderAction {
  undo('undo'),
  redo('redo'),
  toggleViewMode('toggle_view_mode'),
  export('export'),
  share('share'),
  toggleFullscreen('toggle_fullscreen'),
  rename('rename'),
  close('close');

  const CanvasHeaderAction(this.wireValue);

  final String wireValue;

  static CanvasHeaderAction fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in CanvasHeaderAction.values) {
      if (value.wireValue == normalized) return value;
    }
    return CanvasHeaderAction.toggleViewMode;
  }
}

/// Immutable version snapshot stored inside the undo/redo stack (`US-37`).
@immutable
class CanvasDocumentSnapshot {
  const CanvasDocumentSnapshot({
    required this.version,
    required this.title,
    required this.content,
    required this.savedAt,
    this.summary = '',
  });

  final int version;
  final String title;
  final String content;
  final DateTime savedAt;
  final String summary;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'title': title,
        'content': content,
        'savedAt': savedAt.toUtc().toIso8601String(),
        'summary': summary,
      };

  factory CanvasDocumentSnapshot.fromJson(Map<String, dynamic> json) {
    return CanvasDocumentSnapshot(
      version: (json['version'] as num?)?.toInt() ?? 1,
      title: (json['title'] as String?) ?? 'Untitled Draft',
      content: (json['content'] as String?) ?? '',
      savedAt: DateTime.tryParse((json['savedAt'] as String?) ?? '')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      summary: (json['summary'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CanvasDocumentSnapshot &&
            other.version == version &&
            other.title == title &&
            other.content == content &&
            other.savedAt.toUtc() == savedAt.toUtc() &&
            other.summary == summary;
  }

  @override
  int get hashCode =>
      Object.hash(version, title, content, savedAt.toUtc(), summary);
}

/// Bounded undo/redo revision stack for the Canvas document header (`US-37`).
@immutable
class CanvasRevisionHistory {
  const CanvasRevisionHistory({
    required this.undoStack,
    required this.redoStack,
    this.maxEntries = defaultMaxEntries,
  });

  static const int defaultMaxEntries = 50;

  final List<CanvasDocumentSnapshot> undoStack;
  final List<CanvasDocumentSnapshot> redoStack;
  final int maxEntries;

  /// Creates an initial history seeded with [initialSnapshot].
  factory CanvasRevisionHistory.seeded(
    CanvasDocumentSnapshot initialSnapshot, {
    int maxEntries = defaultMaxEntries,
  }) {
    return CanvasRevisionHistory(
      undoStack: <CanvasDocumentSnapshot>[initialSnapshot],
      redoStack: const <CanvasDocumentSnapshot>[],
      maxEntries: maxEntries,
    );
  }

  CanvasDocumentSnapshot get current => undoStack.last;

  int get currentVersion => undoStack.isEmpty ? 1 : undoStack.last.version;

  bool get canUndo => undoStack.length > 1;

  bool get canRedo => redoStack.isNotEmpty;

  /// Pushes a new revision, clearing any forward redo branch.
  CanvasRevisionHistory pushRevision({
    required String title,
    required String content,
    DateTime? savedAt,
    String summary = '',
  }) {
    final nextVersion = currentVersion + 1;
    final snapshot = CanvasDocumentSnapshot(
      version: nextVersion,
      title: title.trim().isEmpty ? 'Untitled Draft' : title.trim(),
      content: content,
      savedAt: (savedAt ?? DateTime.now()).toUtc(),
      summary: summary,
    );
    final updated = <CanvasDocumentSnapshot>[...undoStack, snapshot];
    final overflow = updated.length - maxEntries;
    final bounded = overflow > 0 ? updated.sublist(overflow) : updated;
    return CanvasRevisionHistory(
      undoStack: List<CanvasDocumentSnapshot>.unmodifiable(bounded),
      redoStack: const <CanvasDocumentSnapshot>[],
      maxEntries: maxEntries,
    );
  }

  /// Steps backward one revision if possible.
  CanvasRevisionHistory undo() {
    if (!canUndo) return this;
    final popped = undoStack.last;
    return CanvasRevisionHistory(
      undoStack: List<CanvasDocumentSnapshot>.unmodifiable(
        undoStack.sublist(0, undoStack.length - 1),
      ),
      redoStack: List<CanvasDocumentSnapshot>.unmodifiable(
        <CanvasDocumentSnapshot>[popped, ...redoStack],
      ),
      maxEntries: maxEntries,
    );
  }

  /// Steps forward one revision if possible.
  CanvasRevisionHistory redo() {
    if (!canRedo) return this;
    final restored = redoStack.first;
    return CanvasRevisionHistory(
      undoStack: List<CanvasDocumentSnapshot>.unmodifiable(
        <CanvasDocumentSnapshot>[...undoStack, restored],
      ),
      redoStack: List<CanvasDocumentSnapshot>.unmodifiable(
        redoStack.sublist(1),
      ),
      maxEntries: maxEntries,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'undoStack': undoStack.map((s) => s.toJson()).toList(growable: false),
        'redoStack': redoStack.map((s) => s.toJson()).toList(growable: false),
        'maxEntries': maxEntries,
      };

  factory CanvasRevisionHistory.fromJson(Map<String, dynamic> json) {
    final undoRaw = (json['undoStack'] as List<dynamic>?) ?? const <dynamic>[];
    final redoRaw = (json['redoStack'] as List<dynamic>?) ?? const <dynamic>[];
    final undoParsed = undoRaw
        .whereType<Map<String, dynamic>>()
        .map(CanvasDocumentSnapshot.fromJson)
        .toList(growable: false);
    final redoParsed = redoRaw
        .whereType<Map<String, dynamic>>()
        .map(CanvasDocumentSnapshot.fromJson)
        .toList(growable: false);
    final maxEntries = (json['maxEntries'] as num?)?.toInt() ?? defaultMaxEntries;
    if (undoParsed.isEmpty) {
      return CanvasRevisionHistory.seeded(
        CanvasDocumentSnapshot(
          version: 1,
          title: 'Untitled Draft',
          content: '',
          savedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
        maxEntries: maxEntries,
      );
    }
    return CanvasRevisionHistory(
      undoStack: List<CanvasDocumentSnapshot>.unmodifiable(undoParsed),
      redoStack: List<CanvasDocumentSnapshot>.unmodifiable(redoParsed),
      maxEntries: maxEntries,
    );
  }
}

/// Audit event recorded when a user interacts with `US-37` header controls.
@immutable
class CanvasHeaderActionEvent {
  const CanvasHeaderActionEvent({
    required this.docId,
    required this.action,
    required this.version,
    required this.timestamp,
    this.detail = '',
  });

  final String docId;
  final CanvasHeaderAction action;
  final int version;
  final DateTime timestamp;
  final String detail;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'docId': docId,
        'action': action.wireValue,
        'version': version,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'detail': detail,
      };

  factory CanvasHeaderActionEvent.fromJson(Map<String, dynamic> json) {
    return CanvasHeaderActionEvent(
      docId: (json['docId'] as String?) ?? '',
      action: CanvasHeaderAction.fromWire(json['action'] as String?),
      version: (json['version'] as num?)?.toInt() ?? 1,
      timestamp:
          DateTime.tryParse((json['timestamp'] as String?) ?? '')?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      detail: (json['detail'] as String?) ?? '',
    );
  }
}

/// Persisted legal document model aligned with the 14-field Firestore
/// `LegalDocument` contract plus local `US-37` Canvas Header state/history.
@immutable
class CanvasDocumentRecord {
  const CanvasDocumentRecord({
    required this.docId,
    required this.userId,
    required this.title,
    required this.nepaliTitle,
    required this.statuteBadge,
    this.landlordName = '',
    this.tenantName = '',
    this.propertyAddress = '',
    this.monthlyRentNpr = 0,
    this.securityDepositNpr = 0,
    this.durationText = '',
    this.utilitiesText = '',
    this.disputeText = '',
    required this.body,
    required this.createdAt,
    required this.updatedAt,
    this.viewMode = CanvasViewMode.edit,
    this.saveStatus = CanvasSaveStatus.saved,
    this.isFullscreen = false,
    required this.history,
  });

  final String docId;
  final String userId;
  final String title;
  final String nepaliTitle;
  final String statuteBadge;
  final String landlordName;
  final String tenantName;
  final String propertyAddress;
  final int monthlyRentNpr;
  final int securityDepositNpr;
  final String durationText;
  final String utilitiesText;
  final String disputeText;
  final String body;
  final DateTime createdAt;
  final DateTime updatedAt;
  final CanvasViewMode viewMode;
  final CanvasSaveStatus saveStatus;
  final bool isFullscreen;
  final CanvasRevisionHistory history;

  int get version => history.currentVersion;
  bool get canUndo => history.canUndo;
  bool get canRedo => history.canRedo;

  /// Creates a new v1 document seeded with an initial revision snapshot.
  factory CanvasDocumentRecord.create({
    required String docId,
    required String userId,
    required String title,
    String nepaliTitle = '',
    String statuteBadge = 'Muluki Civil Code 2074',
    String landlordName = '',
    String tenantName = '',
    String propertyAddress = '',
    int monthlyRentNpr = 0,
    int securityDepositNpr = 0,
    String durationText = '',
    String utilitiesText = '',
    String disputeText = '',
    String body = '',
    DateTime? now,
    CanvasViewMode viewMode = CanvasViewMode.edit,
    CanvasSaveStatus saveStatus = CanvasSaveStatus.saved,
    bool isFullscreen = false,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    final safeTitle = title.trim().isEmpty ? 'Untitled Draft' : title.trim();
    return CanvasDocumentRecord(
      docId: docId.trim(),
      userId: userId.trim(),
      title: safeTitle,
      nepaliTitle: nepaliTitle.trim(),
      statuteBadge: statuteBadge.trim(),
      landlordName: landlordName.trim(),
      tenantName: tenantName.trim(),
      propertyAddress: propertyAddress.trim(),
      monthlyRentNpr: monthlyRentNpr,
      securityDepositNpr: securityDepositNpr,
      durationText: durationText.trim(),
      utilitiesText: utilitiesText.trim(),
      disputeText: disputeText.trim(),
      body: body,
      createdAt: ts,
      updatedAt: ts,
      viewMode: viewMode,
      saveStatus: saveStatus,
      isFullscreen: isFullscreen,
      history: CanvasRevisionHistory.seeded(
        CanvasDocumentSnapshot(
          version: 1,
          title: safeTitle,
          content: body,
          savedAt: ts,
          summary: 'Initial draft',
        ),
      ),
    );
  }

  /// Strict 14-field Firestore `LegalDocument` payload matching
  /// `firebase-blueprint.json`.
  Map<String, dynamic> toFirestoreMap() => <String, dynamic>{
        'userId': userId,
        'title': title,
        'nepaliTitle': nepaliTitle,
        'statuteBadge': statuteBadge,
        'landlordName': landlordName,
        'tenantName': tenantName,
        'propertyAddress': propertyAddress,
        'monthlyRentNpr': monthlyRentNpr,
        'securityDepositNpr': securityDepositNpr,
        'durationText': durationText,
        'utilitiesText': utilitiesText,
        'disputeText': disputeText.isEmpty ? body : disputeText,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toJson() => <String, dynamic>{
        'docId': docId,
        'userId': userId,
        'title': title,
        'nepaliTitle': nepaliTitle,
        'statuteBadge': statuteBadge,
        'landlordName': landlordName,
        'tenantName': tenantName,
        'propertyAddress': propertyAddress,
        'monthlyRentNpr': monthlyRentNpr,
        'securityDepositNpr': securityDepositNpr,
        'durationText': durationText,
        'utilitiesText': utilitiesText,
        'disputeText': disputeText,
        'body': body,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'viewMode': viewMode.wireValue,
        'saveStatus': saveStatus.wireValue,
        'isFullscreen': isFullscreen,
        'history': history.toJson(),
      };

  factory CanvasDocumentRecord.fromJson(Map<String, dynamic> json) {
    final createdAt =
        DateTime.tryParse((json['createdAt'] as String?) ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final updatedAt =
        DateTime.tryParse((json['updatedAt'] as String?) ?? '')?.toUtc() ??
            createdAt;
    final title = (json['title'] as String?) ?? 'Untitled Draft';
    final body = (json['body'] as String?) ??
        (json['disputeText'] as String?) ??
        '';
    final historyRaw = json['history'];
    final history = historyRaw is Map<String, dynamic>
        ? CanvasRevisionHistory.fromJson(historyRaw)
        : CanvasRevisionHistory.seeded(
            CanvasDocumentSnapshot(
              version: 1,
              title: title,
              content: body,
              savedAt: updatedAt,
              summary: 'Loaded draft',
            ),
          );
    return CanvasDocumentRecord(
      docId: (json['docId'] as String?) ?? '',
      userId: (json['userId'] as String?) ?? '',
      title: title,
      nepaliTitle: (json['nepaliTitle'] as String?) ?? '',
      statuteBadge: (json['statuteBadge'] as String?) ?? '',
      landlordName: (json['landlordName'] as String?) ?? '',
      tenantName: (json['tenantName'] as String?) ?? '',
      propertyAddress: (json['propertyAddress'] as String?) ?? '',
      monthlyRentNpr: (json['monthlyRentNpr'] as num?)?.toInt() ?? 0,
      securityDepositNpr: (json['securityDepositNpr'] as num?)?.toInt() ?? 0,
      durationText: (json['durationText'] as String?) ?? '',
      utilitiesText: (json['utilitiesText'] as String?) ?? '',
      disputeText: (json['disputeText'] as String?) ?? '',
      body: body,
      createdAt: createdAt,
      updatedAt: updatedAt,
      viewMode: CanvasViewMode.fromWire(json['viewMode'] as String?),
      saveStatus: CanvasSaveStatus.fromWire(json['saveStatus'] as String?),
      isFullscreen: (json['isFullscreen'] as bool?) ?? false,
      history: history,
    );
  }

  CanvasDocumentRecord copyWith({
    String? title,
    String? nepaliTitle,
    String? statuteBadge,
    String? landlordName,
    String? tenantName,
    String? propertyAddress,
    int? monthlyRentNpr,
    int? securityDepositNpr,
    String? durationText,
    String? utilitiesText,
    String? disputeText,
    String? body,
    DateTime? updatedAt,
    CanvasViewMode? viewMode,
    CanvasSaveStatus? saveStatus,
    bool? isFullscreen,
    CanvasRevisionHistory? history,
  }) {
    return CanvasDocumentRecord(
      docId: docId,
      userId: userId,
      title: title ?? this.title,
      nepaliTitle: nepaliTitle ?? this.nepaliTitle,
      statuteBadge: statuteBadge ?? this.statuteBadge,
      landlordName: landlordName ?? this.landlordName,
      tenantName: tenantName ?? this.tenantName,
      propertyAddress: propertyAddress ?? this.propertyAddress,
      monthlyRentNpr: monthlyRentNpr ?? this.monthlyRentNpr,
      securityDepositNpr: securityDepositNpr ?? this.securityDepositNpr,
      durationText: durationText ?? this.durationText,
      utilitiesText: utilitiesText ?? this.utilitiesText,
      disputeText: disputeText ?? this.disputeText,
      body: body ?? this.body,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      viewMode: viewMode ?? this.viewMode,
      saveStatus: saveStatus ?? this.saveStatus,
      isFullscreen: isFullscreen ?? this.isFullscreen,
      history: history ?? this.history,
    );
  }
}
