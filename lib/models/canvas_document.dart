import 'package:flutter/foundation.dart';

import 'statute_models.dart';

/// Persistent representation of an active legal agreement drafted in the Wakil
/// Document Canvas, matching `LegalDocument` in `firebase-blueprint.json`
/// (`/users/{userId}/documents/{docId}`).
@immutable
class DraftingCanvasDocument {
  /// Firestore document ID (`docId`).
  final String id;

  /// UID of the authenticated owner.
  final String userId;

  /// English title of the legal instrument.
  final String title;

  /// Devanagari title of the legal instrument.
  final String nepaliTitle;

  /// Statutory compliance badge text (e.g., `'Muluki Dewani 2074 Compliant'`).
  final String statuteBadge;

  /// First party / Landlord name.
  final String landlordName;

  /// Second party / Tenant name.
  final String tenantName;

  /// Premises location description.
  final String propertyAddress;

  /// Monthly rental amount in NPR.
  final int monthlyRentNpr;

  /// Refundable security deposit in NPR.
  final int securityDepositNpr;

  /// Clause 3 duration and renewal terms.
  final String durationText;

  /// Clause 4 utilities and maintenance obligations.
  final String utilitiesText;

  /// Clause 5 dispute settlement clause (also holds inserted statutory quotes).
  final String disputeText;

  /// UTC timestamp of document creation.
  final DateTime createdAt;

  /// UTC timestamp of last update.
  final DateTime updatedAt;

  /// Creates an immutable [DraftingCanvasDocument].
  const DraftingCanvasDocument({
    required this.id,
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
    required this.createdAt,
    required this.updatedAt,
  });

  /// Creates a default empty drafting canvas document for a user.
  factory DraftingCanvasDocument.starter({
    required String id,
    required String userId,
    DateTime? now,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    return DraftingCanvasDocument(
      id: id,
      userId: userId,
      title: 'Residential Lease Agreement Draft',
      nepaliTitle: 'आवासीय घरबहाल सम्झौता मस्यौदा',
      statuteBadge: 'Muluki Dewani 2074',
      landlordName: '',
      tenantName: '',
      propertyAddress: '',
      monthlyRentNpr: 0,
      securityDepositNpr: 0,
      durationText: '12 months commencing from signing date.',
      utilitiesText: 'Electricity, water, and waste charges borne by tenant.',
      disputeText:
          'Any dispute shall first be settled amicably, failing which the parties reserve rights under applicable Nepalese law.',
      createdAt: ts,
      updatedAt: ts,
    );
  }

  /// Returns a copy with selected fields replaced.
  DraftingCanvasDocument copyWith({
    String? id,
    String? userId,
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
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return DraftingCanvasDocument(
      id: id ?? this.id,
      userId: userId ?? this.userId,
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
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Serializes this document matching `LegalDocument` in
  /// `firebase-blueprint.json`.
  Map<String, dynamic> toFirestoreMap() {
    return <String, dynamic>{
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
      'createdAt': createdAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  /// Serializes this document for local JSON persistence (includes [id]).
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      ...toFirestoreMap(),
    };
  }

  /// Reconstructs a [DraftingCanvasDocument] from JSON or Firestore data.
  factory DraftingCanvasDocument.fromJson(
    Map<String, dynamic> json, {
    String? id,
  }) {
    final now = DateTime.now().toUtc();
    final createdAt = _parseDate(json['createdAt'], fallback: now);
    final updatedAt = _parseDate(json['updatedAt'], fallback: createdAt);
    return DraftingCanvasDocument(
      id: id ?? (json['id'] as String? ?? ''),
      userId: json['userId'] as String? ?? '',
      title: json['title'] as String? ?? 'Legal Agreement Draft',
      nepaliTitle: json['nepaliTitle'] as String? ?? 'कानुनी मस्यौदा',
      statuteBadge: json['statuteBadge'] as String? ?? 'Nepal Law Grounded',
      landlordName: json['landlordName'] as String? ?? '',
      tenantName: json['tenantName'] as String? ?? '',
      propertyAddress: json['propertyAddress'] as String? ?? '',
      monthlyRentNpr: _parseInt(json['monthlyRentNpr']),
      securityDepositNpr: _parseInt(json['securityDepositNpr']),
      durationText: json['durationText'] as String? ?? '',
      utilitiesText: json['utilitiesText'] as String? ?? '',
      disputeText: json['disputeText'] as String? ?? '',
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DraftingCanvasDocument &&
        other.id == id &&
        other.userId == userId &&
        other.title == title &&
        other.nepaliTitle == nepaliTitle &&
        other.statuteBadge == statuteBadge &&
        other.landlordName == landlordName &&
        other.tenantName == tenantName &&
        other.propertyAddress == propertyAddress &&
        other.monthlyRentNpr == monthlyRentNpr &&
        other.securityDepositNpr == securityDepositNpr &&
        other.durationText == durationText &&
        other.utilitiesText == utilitiesText &&
        other.disputeText == disputeText &&
        other.createdAt.toUtc() == createdAt.toUtc() &&
        other.updatedAt.toUtc() == updatedAt.toUtc();
  }

  @override
  int get hashCode => Object.hash(
        id,
        userId,
        title,
        nepaliTitle,
        statuteBadge,
        landlordName,
        tenantName,
        propertyAddress,
        monthlyRentNpr,
        securityDepositNpr,
        durationText,
        utilitiesText,
        disputeText,
        createdAt.toUtc(),
        updatedAt.toUtc(),
      );
}

DateTime _parseDate(dynamic value, {required DateTime fallback}) {
  if (value is DateTime) return value.toUtc();
  if (value is String) {
    final parsed = DateTime.tryParse(value);
    if (parsed != null) return parsed.toUtc();
  }
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }
  return fallback.toUtc();
}

int _parseInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

/// Deterministic formatter and appender for inserting verified statutory
/// quotes into an active [DraftingCanvasDocument] (`US-34`).
class CanvasCitationFormatter {
  CanvasCitationFormatter._();

  /// Formats a [statute] quote block for the chosen [languageTab].
  static String formatQuoteBlock(
    StatuteReference statute, {
    StatuteLanguageTab languageTab = StatuteLanguageTab.english,
  }) {
    final verbatim = statute.textForTab(languageTab).trim();
    final header = statute.kind == CitationKind.nkpPrecedent
        ? '[${statute.citationLabel} — ${statute.provenanceSource}]'
        : '[${statute.citationLabel} | ${statute.actNo} | ${statute.chapter}]';
    return '$header\n"$verbatim"';
  }

  /// Appends a formatted statutory citation quote to [document.disputeText].
  ///
  /// Returns `(document, inserted)` where `inserted` is `false` if the exact
  /// quote block is already present in the document.
  static ({DraftingCanvasDocument document, bool inserted}) appendCitationQuote(
    DraftingCanvasDocument document,
    StatuteReference statute, {
    StatuteLanguageTab languageTab = StatuteLanguageTab.english,
    DateTime? now,
  }) {
    final quoteBlock = formatQuoteBlock(statute, languageTab: languageTab);
    final existing = document.disputeText.trim();
    if (existing.contains(quoteBlock)) {
      return (document: document, inserted: false);
    }

    final nextDispute =
        existing.isEmpty ? quoteBlock : '$existing\n\n$quoteBlock';
    final nextBadge =
        statute.isVerified && !document.statuteBadge.contains(statute.citationLabel)
            ? statute.citationLabel
            : document.statuteBadge;

    return (
      document: document.copyWith(
        disputeText: nextDispute,
        statuteBadge: nextBadge,
        updatedAt: (now ?? DateTime.now()).toUtc(),
      ),
      inserted: true,
    );
  }
}
