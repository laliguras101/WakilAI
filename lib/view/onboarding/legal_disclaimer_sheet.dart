import 'package:flutter/material.dart';
import '../../constants/app_colors.dart';

/// US-02 & US-03: Mandatory Legal Disclaimer Bottom Sheet with Consent Validation
class LegalDisclaimerSheet extends StatefulWidget {
  final VoidCallback onAccepted;
  final VoidCallback onSkip;

  const LegalDisclaimerSheet({
    super.key,
    required this.onAccepted,
    required this.onSkip,
  });

  @override
  State<LegalDisclaimerSheet> createState() => _LegalDisclaimerSheetState();
}

class _LegalDisclaimerSheetState extends State<LegalDisclaimerSheet> {
  bool _isScopeExpanded = false;
  bool _hasAgreed = false;
  String? _errorMessage;

  void _validateAndProceed() {
    if (!_hasAgreed) {
      setState(() {
        _errorMessage =
            'You must agree to the Terms & Legal Disclaimer to continue.';
      });
      return;
    }
    setState(() {
      _errorMessage = null;
    });
    widget.onAccepted();
  }

  void _toggleAgreement(bool? value) {
    setState(() {
      _hasAgreed = value ?? false;
      if (_hasAgreed) {
        _errorMessage = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
        border: Border.all(color: AppColors.hairline),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.14),
            blurRadius: 40,
            spreadRadius: -8,
            offset: const Offset(0, 22),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.outlineVariant.withValues(alpha: 0.60),
                    borderRadius: BorderRadius.circular(9999),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      gradient: AppColors.accentGradient,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: AppColors.accentShadow(alpha: 0.22),
                    ),
                    child: const Icon(
                      Icons.gavel_rounded,
                      size: 19,
                      color: AppColors.surfacePure,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'AI Legal Information • कानुनी सूचना',
                      key: Key('disclaimer_title'),
                      style: TextStyle(
                        fontSize: 19,
                        height: 24 / 19,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'Wakil uses advanced AI to help navigate Nepali legal statutes, court procedures, and legal documents. It is provided strictly for informational purposes and does not constitute formal legal counsel. (वकिलले नेपाली ऐन, नियम र कार्यविधि बुझ्न सहयोग गर्दछ।)',
                style: TextStyle(
                  fontSize: 13,
                  height: 19 / 13,
                  fontWeight: FontWeight.w400,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              // Collapsible Terms Accordion
              Container(
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    InkWell(
                      key: const Key('scope_accordion_toggle'),
                      onTap: () {
                        setState(() {
                          _isScopeExpanded = !_isScopeExpanded;
                        });
                      },
                      borderRadius: BorderRadius.circular(16),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Expanded(
                              child: Text(
                                'Coverage & Statutory Scope',
                                style: TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 13,
                                  height: 18 / 13,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            AnimatedRotation(
                              turns: _isScopeExpanded ? 0.5 : 0,
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              child: const Icon(
                                Icons.expand_more,
                                size: 20,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: _isScopeExpanded
                          ? const Padding(
                              padding: EdgeInsets.fromLTRB(14, 0, 14, 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Divider(
                                    color: AppColors.surfaceHighest,
                                    height: 1,
                                    thickness: 1,
                                  ),
                                  SizedBox(height: 8),
                                  Text(
                                    '• Grounded exclusively in Constitution of Nepal & Muluki Codes (मुलुकी संहिता).\n• Under the Legal Practitioners Act 2050 (नेपाल कानुन व्यवसायी परिषद ऐन, २०५०), this AI provides statutory legal reference, not certified courtroom advocacy.\n• Real-time advocate consultation required for official court proceedings.\n• All communications are encrypted.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // US-03: Mandatory Agreement Checkbox
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    key: const Key('consent_checkbox'),
                    value: _hasAgreed,
                    activeColor: AppColors.accent,
                    checkColor: AppColors.surfacePure,
                    side: const BorderSide(
                      color: AppColors.textMuted,
                      width: 1.5,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(5),
                    ),
                    onChanged: _toggleAgreement,
                  ),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => _toggleAgreement(!_hasAgreed),
                      child: const Padding(
                        padding: EdgeInsets.only(top: 6.0),
                        child: Text(
                          'I understand Wakil provides legal information, not formal legal counsel. (म स्वीकार गर्दछु कि वकिलले कानुनी जानकारी मात्र प्रदान गर्दछ।)',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_errorMessage != null)
                Container(
                  margin: const EdgeInsets.only(top: 6, bottom: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 16,
                        color: AppColors.crimsonError,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(
                            color: AppColors.crimsonError,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 14),
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                width: double.infinity,
                height: 54,
                decoration: BoxDecoration(
                  gradient: _hasAgreed
                      ? AppColors.brandGradient
                      : null,
                  color: _hasAgreed ? null : AppColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: _hasAgreed
                      ? AppColors.softShadow(alpha: 0.2, blur: 24, y: 10)
                      : null,
                ),
                child: ElevatedButton(
                  key: const Key('accept_continue_button'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    foregroundColor: _hasAgreed
                        ? AppColors.surfacePure
                        : AppColors.textMuted,
                    disabledForegroundColor: AppColors.textMuted,
                    shadowColor: Colors.transparent,
                    elevation: 0,
                    shape: const StadiumBorder(),
                  ),
                  onPressed: _validateAndProceed,
                  child: const Text(
                    'Accept & Continue',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                key: const Key('skip_auth_button'),
                onPressed: widget.onSkip,
                child: const Text(
                  'Skip Auth (Test Mode)',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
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
