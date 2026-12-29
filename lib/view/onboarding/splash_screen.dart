import 'package:flutter/material.dart';
import '../../constants/app_colors.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';
import 'legal_disclaimer_sheet.dart';

/// US-01: Onboarding Splash Screen & Emblem Branding
class SplashScreen extends StatefulWidget {
  final VoidCallback onContinueToAuth;
  final VoidCallback onSkipAuth;
  final bool hasAcceptedDisclaimer;
  final Future<bool> Function()? checkDisclaimerAccepted;

  const SplashScreen({
    super.key,
    required this.onContinueToAuth,
    required this.onSkipAuth,
    this.hasAcceptedDisclaimer = false,
    this.checkDisclaimerAccepted,
  });

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  bool _isCheckingDisclaimer = false;

  Future<void> _handleGetStarted() async {
    if (_isCheckingDisclaimer) {
      return;
    }
    if (widget.hasAcceptedDisclaimer) {
      widget.onContinueToAuth();
      return;
    }
    final checkCallback = widget.checkDisclaimerAccepted;
    if (checkCallback != null) {
      setState(() {
        _isCheckingDisclaimer = true;
      });
      var accepted = false;
      try {
        accepted = await checkCallback();
      } finally {
        if (mounted) {
          setState(() {
            _isCheckingDisclaimer = false;
          });
        }
      }
      if (!mounted) {
        return;
      }
      if (accepted) {
        widget.onContinueToAuth();
        return;
      }
    }
    _showDisclaimer(context);
  }

  void _showDisclaimer(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => LegalDisclaimerSheet(
        onAccepted: () {
          Navigator.pop(ctx);
          widget.onContinueToAuth();
        },
        onSkip: () {
          Navigator.pop(ctx);
          widget.onSkipAuth();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surfacePure,
      body: AuroraBackground(
        showGrid: true,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: IntrinsicHeight(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24.0),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Spacer(),
                              // Centered Brand Stage
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 24.0,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    FadeSlideIn(
                                      child: _EmblemStage(
                                        child: Container(
                                          key: const Key('splash_emblem'),
                                          width: 124,
                                          height: 124,
                                          decoration: BoxDecoration(
                                            color: AppColors.surfacePure,
                                            borderRadius: BorderRadius.circular(
                                              36,
                                            ),
                                            border: Border.all(
                                              color: AppColors.surfacePure
                                                  .withValues(alpha: 0.9),
                                              width: 1.5,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: AppColors.accent
                                                    .withValues(alpha: 0.16),
                                                blurRadius: 44,
                                                offset: const Offset(0, 18),
                                              ),
                                              BoxShadow(
                                                color: AppColors.primaryBlack
                                                    .withValues(alpha: 0.08),
                                                blurRadius: 18,
                                                offset: const Offset(0, 8),
                                              ),
                                            ],
                                          ),
                                          child: const Center(
                                            child: WakilLogo(size: 84),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 28),
                                    const FadeSlideIn(
                                      delay: Duration(milliseconds: 90),
                                      child: Text(
                                        'Wakil',
                                        key: Key('app_title'),
                                        style: TextStyle(
                                          fontSize: 38,
                                          height: 44 / 38,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.textPrimary,
                                          letterSpacing: -1.2,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    const FadeSlideIn(
                                      delay: Duration(milliseconds: 150),
                                      child: Text(
                                        'Legal Intelligence for Nepal',
                                        key: Key('app_tagline'),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 15,
                                          height: 22 / 15,
                                          fontWeight: FontWeight.w500,
                                          color: AppColors.textSecondary,
                                          letterSpacing: -0.1,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 22),
                                    const FadeSlideIn(
                                      delay: Duration(milliseconds: 210),
                                      child: GradientPill(
                                        icon: Icons.verified_outlined,
                                        label: 'CONSTITUTION  •  MULUKI CODES',
                                        gradient: AppColors.brandGradient,
                                      ),
                                    ),
                                    const SizedBox(height: 30),
                                    // Feature highlights
                                    const FadeSlideIn(
                                      delay: Duration(milliseconds: 270),
                                      child: _FeatureRow(),
                                    ),
                                  ],
                                ),
                              ),
                              const Spacer(),
                              // Bottom Pinned Actions
                              FadeSlideIn(
                                delay: const Duration(milliseconds: 330),
                                beginOffset: const Offset(0, 0.14),
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 24.0),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      PressableScale(
                                        onTap: _isCheckingDisclaimer
                                            ? null
                                            : _handleGetStarted,
                                        child: Container(
                                          width: double.infinity,
                                          height: 56,
                                          decoration: BoxDecoration(
                                            gradient: AppColors.brandGradient,
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            boxShadow:
                                                AppColors.softShadow(
                                                  alpha: 0.22,
                                                  blur: 26,
                                                  y: 12,
                                                ),
                                          ),
                                          child: ElevatedButton(
                                            key: const Key(
                                              'get_started_button',
                                            ),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  Colors.transparent,
                                              foregroundColor:
                                                  AppColors.surfacePure,
                                              shadowColor: Colors.transparent,
                                              elevation: 0,
                                              shape: const StadiumBorder(),
                                            ),
                                            onPressed: _isCheckingDisclaimer
                                                ? null
                                                : _handleGetStarted,
                                            child: AnimatedSwitcher(
                                              duration: const Duration(
                                                milliseconds: 200,
                                              ),
                                              child: _isCheckingDisclaimer
                                                  ? const SizedBox(
                                                      key: ValueKey(
                                                        'splash_loading',
                                                      ),
                                                      width: 20,
                                                      height: 20,
                                                      child:
                                                          CircularProgressIndicator(
                                                            strokeWidth: 2,
                                                            color: AppColors
                                                                .surfacePure,
                                                          ),
                                                    )
                                                  : const Row(
                                                      key: ValueKey(
                                                        'splash_label',
                                                      ),
                                                      mainAxisAlignment:
                                                          MainAxisAlignment
                                                              .center,
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Text(
                                                          'Get Started',
                                                          style: TextStyle(
                                                            fontSize: 16,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                          ),
                                                        ),
                                                        SizedBox(width: 8),
                                                        Icon(
                                                          Icons.arrow_forward,
                                                          size: 18,
                                                        ),
                                                      ],
                                                    ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextButton(
                                        key: const Key('skip_to_test_mode'),
                                        onPressed: widget.onSkipAuth,
                                        child: const Text(
                                          'Explore in Test Mode',
                                          style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      const Text(
                                        'Made by theWrongBrothers',
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                          color: AppColors.textMuted,
                                          letterSpacing: 0.2,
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
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Soft halo ring that sits behind the emblem stage.
class _EmblemStage extends StatelessWidget {
  final Widget child;

  const _EmblemStage({required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 190,
          height: 190,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                AppColors.accent.withValues(alpha: 0.14),
                AppColors.accent.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow();

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          _FeatureChip(icon: Icons.menu_book_outlined, label: 'Statutes'),
          SizedBox(width: 10),
          _FeatureChip(icon: Icons.gavel_outlined, label: 'Case Law'),
          SizedBox(width: 10),
          _FeatureChip(icon: Icons.shield_outlined, label: 'Cited'),
        ],
      ),
    );
  }
}

class _FeatureChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _FeatureChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.surfacePure.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: AppColors.ink),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textOnVariant,
            ),
          ),
        ],
      ),
    );
  }
}
