import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';

/// Transparent Privacy & Data Disclosure sheet explaining exactly what Wakil
/// processes, stores, and retains (`Individual Privacy Act 2075` alignment).
class PrivacyDisclosureSheet extends StatelessWidget {
  final bool isNepali;

  const PrivacyDisclosureSheet({super.key, this.isNepali = false});

  static Future<void> show(BuildContext context, {bool isNepali = false}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => PrivacyDisclosureSheet(isNepali: isNepali),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String, String)>[
      (
        Icons.badge_outlined,
        isNepali ? 'खाता जानकारी' : 'Account Identity',
        isNepali
            ? 'Firebase प्रमाणीकरण मार्फत नाम, इमेल र प्रमाणित स्थिति मात्र सेवा पहुँच तथा सुरक्षाका लागि प्रयोग गरिन्छ।'
            : 'Firebase Auth name, email, and verification status are used only to authenticate your account and enforce access controls.',
      ),
      (
        Icons.analytics_outlined,
        isNepali ? 'सेवा टेलिमेट्री' : 'Operational Telemetry',
        isNepali
            ? 'एप संस्करण, प्लेटफर्म, भाषा, मोडेल, टोकन संख्या, समय (latency), र त्रुटि कोड सेवा सुधारका लागि राखिन्छ।'
            : 'App version, platform, language, model used, token counts, latency, RAG/NKP hit flags, and error codes are logged to keep the service reliable.',
      ),
      (
        Icons.mic_none_outlined,
        isNepali ? 'आवाज र क्यामेरा' : 'Microphone & Camera',
        isNepali
            ? 'अनुमति लिएपछि मात्र प्रयोग हुन्छ। आवाज ट्रान्सक्रिप्सनका लागि लाइभ स्ट्रिम मात्र गरिन्छ; अडियो फाइल सर्भरमा सेभ हुँदैन।'
            : 'Used only after you grant Android permission during active voice dictation or document scanning. Dictation audio is streamed live and not stored on disk.',
      ),
      (
        Icons.flag_outlined,
        isNepali ? 'रिपोर्ट गरिएका उत्तरहरू' : 'Flagged Feedback Only',
        isNepali
            ? 'तपाईंले थम्ब्स-डाउन वा फ्ल्याग गर्नुभएका उत्तरहरूको अंश मात्र गुणस्तर जाँचका लागि प्रशासन समीक्षामा पठाइन्छ।'
            : 'Only responses you explicitly dislike or flag are sent to the admin quality-review queue. Regular chats remain private to your account.',
      ),
      (
        Icons.auto_delete_outlined,
        isNepali ? 'डेटा अवधारण र नियन्त्रण' : 'Retention & Controls',
        isNepali
            ? 'टेलिमेट्री लगहरू सर्भरको अवधारण अवधि (सामान्यतया ३० दिन) पछि मेटाइन्छन्। तपाईं निजीकरणबाट मेमोरी रोक्न वा च्याट मेटाउन सक्नुहुन्छ।'
            : 'Operational logs are automatically pruned based on the configured retention window (default 30 days). You can pause memory or delete chats anytime from Personalization.',
      ),
    ];

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.privacy_tip_outlined,
                    size: 22,
                    color: AppColors.primaryBlack,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isNepali ? 'गोपनीयता र डेटा जानकारी' : 'Privacy & Data',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                isNepali
                    ? 'नेपालको वैयक्तिक गोपनीयता सम्बन्धी ऐन, २०७५ अनुरूप पारदर्शी जानकारी।'
                    : 'Clear summary of what Wakil collects and why (no background tracking or unpermitted access).',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final item in items) ...[
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLow,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.hairline),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(item.$1, size: 19, color: AppColors.textPrimary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.$2,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      item.$3,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        height: 1.45,
                                        color: AppColors.textOnVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primaryBlack,
                  foregroundColor: AppColors.surfacePure,
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(isNepali ? 'बुझें' : 'Got it'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
