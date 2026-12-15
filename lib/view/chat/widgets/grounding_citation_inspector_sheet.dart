import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants/app_colors.dart';
import '../../../models/grounding_citation.dart';
import 'grounding_citation_chip.dart';

/// Opens the Figma-matched Swiss / Gemini Light Monochrome modal bottom sheet
/// displaying statutory/NKP provenance, grounded excerpt, RAG retrieval
/// signals, verification stamp, and one-tap clipboard copy (`US-29`).
Future<void> showGroundingCitationInspectorSheet(
  BuildContext context, {
  required GroundingCitationChip chip,
  bool isNepali = false,
  VoidCallback? onCopyCitation,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: true,
    enableDrag: true,
    backgroundColor: Colors.transparent,
    barrierColor: AppColors.primaryBlack.withValues(alpha: 0.38),
    builder: (sheetContext) {
      final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.82;
      return Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 560, maxHeight: maxHeight),
          child: GroundingCitationInspectorSheet(
            chip: chip,
            isNepali: isNepali,
            onClose: () => Navigator.of(sheetContext).maybePop(),
            onCopyCitation: onCopyCitation,
          ),
        ),
      );
    },
  );
}

/// Interactive bottom sheet inspecting legal grounding metadata for a tapped
/// [GroundingCitationChip] (`US-29`).
class GroundingCitationInspectorSheet extends StatelessWidget {
  /// Grounded citation chip metadata being inspected.
  final GroundingCitationChip chip;

  /// Whether localized Nepali headings and labels should be displayed.
  final bool isNepali;

  /// Optional custom close handler; defaults to `Navigator.of(context).maybePop()`.
  final VoidCallback? onClose;

  /// Optional callback fired after copying the canonical citation to clipboard.
  final VoidCallback? onCopyCitation;

  /// Creates a [GroundingCitationInspectorSheet].
  const GroundingCitationInspectorSheet({
    super.key,
    required this.chip,
    this.isNepali = false,
    this.onClose,
    this.onCopyCitation,
  });

  String _tr(String en, String np) => isNepali ? np : en;

  String _sourceTypeLabel(GroundingSourceType type) {
    switch (type) {
      case GroundingSourceType.statute:
        return _tr('STATUTE', 'ऐन / संहिता');
      case GroundingSourceType.nkpPrecedent:
        return _tr('NKP PRECEDENT', 'नेकाप नजीर');
      case GroundingSourceType.regulation:
        return _tr('REGULATION', 'नियमावली / निर्देशिका');
      case GroundingSourceType.web:
        return _tr('WEB SOURCE', 'वेब स्रोत');
    }
  }

  String _formatSignalLabel(String rawSignal) {
    final normalized = rawSignal.trim().toLowerCase();
    switch (normalized) {
      case 'dense':
      case 'dense_vector':
      case 'qdrant':
        return _tr('Dense Vector', 'डेन्स भेक्टर');
      case 'bm25':
      case 'lexical':
        return _tr('BM25 Lexical', 'BM25 लेक्सिकल');
      case 'section_exact':
      case 'exact_section':
      case 'exact':
        return _tr('Exact Section', 'सटीक दफा');
      case 'offline_statute_index':
        return _tr('Offline Statute Index', 'अफलाइन ऐन सूचकांक');
      case 'tavily':
        return _tr('Tavily Web', 'ताभिली वेब');
      case 'duckduckgo':
        return _tr('DuckDuckGo Web', 'डकडकगो वेब');
      case 'web':
        return _tr('Web Search', 'वेब खोज');
      default:
        final cleaned = rawSignal.trim().replaceAll('_', ' ');
        return cleaned.isEmpty ? _tr('RAG Signal', 'RAG संकेत') : cleaned;
    }
  }

  String _formatVerifiedTimestamp(DateTime? timestamp) {
    if (timestamp == null) {
      return '';
    }
    final utc = timestamp.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${utc.year}-${two(utc.month)}-${two(utc.day)} '
        '${two(utc.hour)}:${two(utc.minute)} UTC';
  }

  Future<void> _handleCopyCitation(BuildContext context) async {
    final primary = chip.label.trim().isNotEmpty
        ? chip.label.trim()
        : chip.displayBadge.trim();
    final url = chip.url?.trim() ?? '';
    final payload = (url.isNotEmpty && !primary.contains(url))
        ? '$primary\n$url'
        : primary;
    await Clipboard.setData(ClipboardData(text: payload));
    onCopyCitation?.call();
    if (!context.mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            _tr(
              'Citation copied to clipboard',
              'सन्दर्भ क्लिपबोर्डमा कपी गरियो',
            ),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: AppColors.surfacePure,
            ),
          ),
          backgroundColor: AppColors.primaryBlack,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final badgeText = chip.label.trim().isNotEmpty
        ? chip.label.trim()
        : chip.displayBadge.trim();
    final actName = chip.actName?.trim() ?? '';
    final sectionNum = chip.sectionNum?.trim() ?? '';
    final decisionNumber = chip.decisionNumber?.trim() ?? '';
    final url = chip.url?.trim() ?? '';
    final docId = chip.docId?.trim() ?? '';
    final chunkId = chip.chunkId?.trim() ?? '';
    final snippet = chip.snippet?.trim() ?? '';
    final hasExcerpt = snippet.isNotEmpty;
    final excerptText = hasExcerpt
        ? snippet
        : _tr(
            'Verified against the Wakil Nepal statutory & NKP index for $badgeText. Connect the local FastAPI RAG service to stream full verbatim section text.',
            '$badgeText का लागि वकिल नेपाल कानुनी सूचकांकमा सन्दर्भ प्रमाणित गरिएको छ। पूर्ण दफा पाठको लागि स्थानीय FastAPI RAG सेवा जडान गर्नुहोस्।',
          );
    final verifiedTimeLabel = _formatVerifiedTimestamp(chip.verifiedAt);

    final provenanceRows = <({String label, String value, bool monospace})>[
      if (actName.isNotEmpty)
        (
          label: _tr('Act / Source', 'ऐन / स्रोत'),
          value: actName,
          monospace: false,
        ),
      if (sectionNum.isNotEmpty)
        (
          label: _tr('Section / Article', 'दफा / धारा'),
          value: sectionNum,
          monospace: true,
        ),
      if (decisionNumber.isNotEmpty)
        (
          label: _tr('NKP Decision No.', 'निर्णय नं.'),
          value: decisionNumber,
          monospace: true,
        ),
      if (url.isNotEmpty)
        (
          label: _tr('Source URL', 'स्रोत लिङ्क'),
          value: url,
          monospace: true,
        ),
      if (docId.isNotEmpty)
        (
          label: _tr('Corpus Doc ID', 'दस्तावेज ID'),
          value: docId,
          monospace: true,
        ),
      if (chunkId.isNotEmpty)
        (
          label: _tr('Chunk ID', 'खण्ड ID'),
          value: chunkId,
          monospace: true,
        ),
      if (actName.isEmpty &&
          sectionNum.isEmpty &&
          decisionNumber.isEmpty &&
          url.isEmpty)
        (
          label: _tr('Reference', 'सन्दर्भ'),
          value: badgeText,
          monospace: false,
        ),
    ];

    return Container(
      key: const Key('grounding_citation_inspector_sheet'),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border.all(color: AppColors.surfaceHighest),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.12),
            blurRadius: 24,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  key: const Key('grounding_inspector_drag_handle'),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.outlineVariant.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(9999),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          key: const Key('grounding_inspector_source_badge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: GroundingCitationChipWidget.backgroundColorFor(
                              chip.sourceType,
                            ),
                            borderRadius: BorderRadius.circular(9999),
                            border: Border.all(color: AppColors.surfaceHighest),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                GroundingCitationChipWidget.iconFor(
                                  chip.sourceType,
                                ),
                                size: 13,
                                color: AppColors.primaryBlack,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _sourceTypeLabel(chip.sourceType),
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.5,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          key: const Key('grounding_inspector_verified_stamp'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: chip.verified
                                ? AppColors.primaryBlack
                                : AppColors.surfaceLow,
                            borderRadius: BorderRadius.circular(9999),
                            border: Border.all(
                              color: chip.verified
                                  ? AppColors.primaryBlack
                                  : AppColors.surfaceHighest,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                chip.verified
                                    ? Icons.verified_rounded
                                    : Icons.verified_outlined,
                                size: 12.5,
                                color: chip.verified
                                    ? AppColors.surfacePure
                                    : AppColors.textOnVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                chip.verified
                                    ? _tr('VERIFIED', 'प्रमाणित')
                                    : _tr('INSPECTOR', 'निरीक्षण'),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.5,
                                  color: chip.verified
                                      ? AppColors.surfacePure
                                      : AppColors.textOnVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    key: const Key('grounding_inspector_close_button'),
                    tooltip: _tr('Close', 'बन्द गर्नुहोस्'),
                    onPressed:
                        onClose ?? () => Navigator.of(context).maybePop(),
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(
                      Icons.close,
                      size: 20,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        key: const Key('grounding_inspector_monospace_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: GroundingCitationChipWidget.backgroundColorFor(
                            chip.sourceType,
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppColors.primaryBlack,
                            width: 1.2,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              GroundingCitationChipWidget.iconFor(
                                chip.sourceType,
                              ),
                              size: 16,
                              color: AppColors.primaryBlack,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                badgeText,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontFamilyFallback:
                                      GroundingCitationChipWidget
                                          .monospaceFontFallback,
                                  fontSize: 13,
                                  height: 1.35,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primaryBlack,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (chip.verified && verifiedTimeLabel.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          _tr(
                            'Verified locally on $verifiedTimeLabel',
                            'स्थानीय रूपमा प्रमाणित: $verifiedTimeLabel',
                          ),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceCanvas,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.surfaceHighest),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _tr('LEGAL PROVENANCE', 'कानुनी स्रोत विवरण'),
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.55,
                                color: AppColors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 8),
                            for (var i = 0; i < provenanceRows.length; i++) ...[
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 116,
                                    child: Text(
                                      provenanceRows[i].label,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      provenanceRows[i].value,
                                      style: TextStyle(
                                        fontFamily: provenanceRows[i].monospace
                                            ? 'monospace'
                                            : null,
                                        fontFamilyFallback:
                                            provenanceRows[i].monospace
                                            ? GroundingCitationChipWidget
                                                  .monospaceFontFallback
                                            : null,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (i < provenanceRows.length - 1)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 6),
                                  child: Divider(
                                    height: 1,
                                    color: AppColors.surfaceHighest,
                                  ),
                                ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        key: const Key('grounding_inspector_excerpt_box'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.surfaceHighest),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              hasExcerpt
                                  ? _tr(
                                      'GROUNDED EXCERPT',
                                      'प्रमाणित कानुनी अंश',
                                    )
                                  : _tr(
                                      'VERIFIED SOURCE NOTE',
                                      'प्रमाणित स्रोत टिप्पणी',
                                    ),
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.55,
                                color: AppColors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              excerptText,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.5,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _tr('RAG RETRIEVAL SIGNALS', 'RAG प्राप्ति संकेतहरू'),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.55,
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (chip.retrievalSources.isEmpty &&
                              chip.score == null)
                            _SignalPill(
                              label: _tr(
                                'Inline Citation',
                                'अन्तर्निहित सन्दर्भ',
                              ),
                            )
                          else ...[
                            for (final signal in chip.retrievalSources)
                              _SignalPill(label: _formatSignalLabel(signal)),
                            if (chip.score != null)
                              _SignalPill(
                                label: 'RRF ${chip.score!.toStringAsFixed(3)}',
                                monospace: true,
                              ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: ElevatedButton.icon(
                          key: const Key('grounding_inspector_copy_button'),
                          onPressed: () => _handleCopyCitation(context),
                          icon: const Icon(Icons.copy_outlined, size: 17),
                          label: Text(
                            _tr('Copy Citation', 'सन्दर्भ कपी गर्नुहोस्'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primaryBlack,
                            foregroundColor: AppColors.surfacePure,
                            elevation: 0,
                            shape: const StadiumBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SignalPill extends StatelessWidget {
  final String label;
  final bool monospace;

  const _SignalPill({
    required this.label,
    this.monospace = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainer,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: monospace ? 'monospace' : null,
          fontFamilyFallback: monospace
              ? GroundingCitationChipWidget.monospaceFontFallback
              : null,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: AppColors.textOnVariant,
        ),
      ),
    );
  }
}
