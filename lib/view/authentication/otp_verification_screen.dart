import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../constants/app_colors.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';

/// US-09, US-10, US-11: OTP Security Verification Screen (Swiss / Gemini Light Monochrome)
class OtpVerificationScreen extends StatefulWidget {
  final String phoneNumber;
  final VoidCallback onBack;
  final VoidCallback onOtpVerified;
  final int initialTimerSeconds;
  final Future<String?> Function(String code)? onVerifyOtp;
  final Future<String?> Function()? onResendCode;

  const OtpVerificationScreen({
    super.key,
    required this.phoneNumber,
    required this.onBack,
    required this.onOtpVerified,
    this.initialTimerSeconds = 120,
    this.onVerifyOtp,
    this.onResendCode,
  });

  @override
  State<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends State<OtpVerificationScreen> {
  final List<TextEditingController> _controllers =
      List.generate(6, (_) => TextEditingController());
  final List<FocusNode> _focusNodes = List.generate(6, (_) => FocusNode());
  final List<String> _previousDigits = List.filled(6, '');

  late int _timerSeconds;
  Timer? _countdownTimer;
  String? _statusMessage;
  String? _errorMessage;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _timerSeconds = widget.initialTimerSeconds;
    _startTimer();
  }

  void _startTimer() {
    _countdownTimer?.cancel();
    if (_timerSeconds <= 0) {
      return;
    }
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_timerSeconds > 0) {
        setState(() {
          _timerSeconds--;
        });
      } else {
        timer.cancel();
      }
    });
  }

  String _formatTimer(int totalSeconds) {
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _resetOtpBoxes() {
    for (int i = 0; i < _controllers.length; i++) {
      _controllers[i].clear();
      _previousDigits[i] = '';
    }
    _errorMessage = null;
  }

  // US-11: Clear all 6 boxes and refocus Box 1
  void _clearCodeAction() {
    setState(_resetOtpBoxes);
    _focusNodes[0].requestFocus();
  }

  // US-10: Resend SMS code when timer expires
  Future<void> _resendCodeAction() async {
    if (_timerSeconds != 0 || _isSubmitting) {
      return;
    }
    if (widget.onResendCode != null) {
      setState(() {
        _isSubmitting = true;
        _errorMessage = null;
      });
      try {
        final error = await widget.onResendCode!();
        if (!mounted) {
          return;
        }
        if (error != null) {
          setState(() {
            _errorMessage = error;
          });
          return;
        }
      } finally {
        if (mounted) {
          setState(() {
            _isSubmitting = false;
          });
        }
      }
    }
    setState(() {
      _timerSeconds = 120;
      _resetOtpBoxes();
      _statusMessage =
          'A new 6-digit security OTP was sent to ${widget.phoneNumber}.';
    });
    _focusNodes[0].requestFocus();
    _startTimer();
  }

  Future<void> _verifyOtp() async {
    if (_isSubmitting) {
      return;
    }
    final code = _controllers.map((c) => c.text).join();
    if (code.length != 6) {
      setState(() {
        _errorMessage = 'Please enter all 6 digits of the OTP code.';
      });
      return;
    }
    if (widget.onVerifyOtp != null) {
      setState(() {
        _isSubmitting = true;
        _errorMessage = null;
      });
      try {
        final error = await widget.onVerifyOtp!(code);
        if (!mounted) {
          return;
        }
        if (error != null) {
          setState(() {
            _errorMessage = error;
          });
        }
      } finally {
        if (mounted) {
          setState(() {
            _isSubmitting = false;
          });
        }
      }
      return;
    }
    widget.onOtpVerified();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    for (final c in _controllers) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  Widget _buildOtpBox(int index) {
    return Expanded(
      child: Padding(
        padding: EdgeInsets.only(right: index < 5 ? 6 : 0),
        child: ListenableBuilder(
          listenable: _focusNodes[index],
          builder: (context, _) {
            final isFocused = _focusNodes[index].hasFocus;
            final pillBorder = OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: AppColors.hairline),
            );
            return SizedBox(
              height: 48,
              child: TextFormField(
                key: Key('otp_box_$index'),
                controller: _controllers[index],
                focusNode: _focusNodes[index],
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primaryBlack,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: '·',
                  hintStyle: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                  ),
                  filled: true,
                  fillColor: isFocused
                      ? AppColors.accentSoft
                      : AppColors.surfaceLow,
                  contentPadding: EdgeInsets.zero,
                  border: pillBorder,
                  enabledBorder: pillBorder,
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: AppColors.accent,
                      width: 1.6,
                    ),
                  ),
                ),
                onChanged: (value) {
                  var digits = value.replaceAll(RegExp(r'\D'), '');
                  final prev = _previousDigits[index];
                  if (prev.isNotEmpty &&
                      (digits.length >= 7 ||
                          (digits.length >= 2 && digits.length <= 5))) {
                    final withoutLast = digits.substring(0, digits.length - 1);
                    final withoutFirst = digits.substring(1);
                    if (digits.startsWith(prev) && digits.endsWith(prev)) {
                      digits = _controllers[index].selection.baseOffset ==
                              digits.length - 1
                          ? withoutLast
                          : withoutFirst;
                    } else if (digits.startsWith(prev)) {
                      digits = withoutFirst;
                    } else if (digits.endsWith(prev)) {
                      digits = withoutLast;
                    }
                  }
                  if (digits.length > 1) {
                    final startIndex = digits.length >= 6 ? 0 : index;
                    final maxCount = 6 - startIndex;
                    final slice = digits.length > maxCount
                        ? digits.substring(0, maxCount)
                        : digits;
                    for (int offset = 0; offset < slice.length; offset++) {
                      final boxIndex = startIndex + offset;
                      _controllers[boxIndex].value = TextEditingValue(
                        text: slice[offset],
                        selection: const TextSelection.collapsed(offset: 1),
                      );
                      _previousDigits[boxIndex] = slice[offset];
                    }
                    final nextFocusIndex = (startIndex + slice.length) >= 6
                        ? 5
                        : (startIndex + slice.length);
                    _focusNodes[nextFocusIndex].requestFocus();
                  } else if (digits.length == 1) {
                    if (_controllers[index].text != digits) {
                      _controllers[index].value = TextEditingValue(
                        text: digits,
                        selection: const TextSelection.collapsed(offset: 1),
                      );
                    }
                    _previousDigits[index] = digits;
                    if (index < 5) {
                      _focusNodes[index + 1].requestFocus();
                    }
                  } else {
                    _previousDigits[index] = '';
                    if (index > 0) {
                      _focusNodes[index - 1].requestFocus();
                    }
                  }
                  setState(() {
                    _errorMessage = null;
                  });
                },
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isAllFilled = _controllers.every((c) => c.text.isNotEmpty);

    return Scaffold(
      backgroundColor: AppColors.surfacePure,
      body: AuroraBackground(
        child: SafeArea(
        child: Column(
          children: [
            // Clean minimal header with circular back button & WAKIL badge
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: IconButton(
                      key: const Key('otp_back_button'),
                      onPressed: widget.onBack,
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        backgroundColor: AppColors.surfacePure,
                        foregroundColor: AppColors.textPrimary,
                        shape: const CircleBorder(
                          side: BorderSide(color: AppColors.hairline),
                        ),
                      ),
                      icon: const Icon(Icons.arrow_back, size: 20),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfacePure.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(9999),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        WakilLogo(size: 16),
                        SizedBox(width: 6),
                        Text(
                          'WAKIL',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.55,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Centered elevated OTP card
            Expanded(
              child: SingleChildScrollView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: FadeSlideIn(
                      child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        boxShadow: AppColors.softShadow(
                          alpha: 0.10,
                          blur: 40,
                          y: 20,
                        ),
                      ),
                      child: Card(
                        key: const Key('otp_card'),
                        margin: EdgeInsets.zero,
                        elevation: 0,
                        color: AppColors.surfacePure.withValues(alpha: 0.92),
                        surfaceTintColor: Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(28),
                          side: const BorderSide(
                            color: AppColors.hairline,
                            width: 1,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Top icon + quick edit-phone button
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      gradient: AppColors.accentGradient,
                                      borderRadius: BorderRadius.circular(13),
                                      boxShadow: AppColors.accentShadow(
                                        alpha: 0.22,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.lock_outline,
                                      size: 19,
                                      color: AppColors.surfacePure,
                                    ),
                                  ),
                                  SizedBox(
                                    width: 32,
                                    height: 32,
                                    child: IconButton(
                                      onPressed: widget.onBack,
                                      padding: EdgeInsets.zero,
                                      tooltip: 'Edit phone number',
                                      style: IconButton.styleFrom(
                                        backgroundColor: AppColors.surfaceLow,
                                        foregroundColor:
                                            AppColors.textSecondary,
                                        shape: const CircleBorder(),
                                      ),
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 16,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),

                              const Text(
                                'Enter 6-digit code • फोन प्रमाणीकरण',
                                key: Key('otp_title'),
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.5,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text.rich(
                                TextSpan(
                                  text: 'Sent via SMS to ',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: AppColors.textSecondary,
                                    height: 18 / 13,
                                  ),
                                  children: [
                                    TextSpan(
                                      text: widget.phoneNumber,
                                      style: const TextStyle(
                                        color: AppColors.primaryBlack,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 20),

                              // US-09: 6 pill OTP boxes
                              Row(
                                children: List.generate(6, _buildOtpBox),
                              ),
                              const SizedBox(height: 8),

                              // US-11: Clear Code action
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  key: const Key('otp_clear_button'),
                                  onPressed: _clearCodeAction,
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.textSecondary,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(Icons.close, size: 15),
                                  label: const Text(
                                    'Clear Code',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),

                              // US-10: Live countdown timer & Resend via SMS
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.surfaceLow,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.schedule,
                                          size: 16,
                                          color: AppColors.textSecondary,
                                        ),
                                        const SizedBox(width: 6),
                                        const Text(
                                          'Resend code in ',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                        Text(
                                          _formatTimer(_timerSeconds),
                                          key: const Key('otp_timer_text'),
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                            color: _timerSeconds > 0
                                                ? AppColors.primaryBlack
                                                : AppColors.crimsonError,
                                          ),
                                        ),
                                      ],
                                    ),
                                    Opacity(
                                      opacity: _timerSeconds == 0 ? 1.0 : 0.5,
                                      child: TextButton(
                                        key: const Key('otp_resend_button'),
                                        onPressed: _timerSeconds == 0
                                            ? _resendCodeAction
                                            : null,
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 4,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: Text(
                                          'Resend via SMS',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: _timerSeconds == 0
                                                ? AppColors.primaryBlack
                                                : AppColors.textMuted,
                                            decoration: _timerSeconds == 0
                                                ? TextDecoration.underline
                                                : TextDecoration.none,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              if (_statusMessage != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.surfaceContainer,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.check_circle_outline,
                                        size: 16,
                                        color: AppColors.primaryBlack,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _statusMessage!,
                                          style: const TextStyle(
                                            color: AppColors.textPrimary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              if (_errorMessage != null) ...[
                                const SizedBox(height: 12),
                                Container(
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
                                          key: const Key('otp_error_message'),
                                          style: const TextStyle(
                                            color: AppColors.onErrorContainer,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              const SizedBox(height: 20),

                              // Verify & Proceed pill CTA
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 240),
                                curve: Curves.easeOutCubic,
                                height: 54,
                                decoration: BoxDecoration(
                                  gradient: (isAllFilled && !_isSubmitting)
                                      ? AppColors.brandGradient
                                      : null,
                                  color: (isAllFilled && !_isSubmitting)
                                      ? null
                                      : AppColors.surfaceHigh,
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: (isAllFilled && !_isSubmitting)
                                      ? AppColors.softShadow(
                                          alpha: 0.22,
                                          blur: 24,
                                          y: 10,
                                        )
                                      : null,
                                ),
                                child: ElevatedButton(
                                  key: const Key('otp_verify_button'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.transparent,
                                    foregroundColor: AppColors.surfacePure,
                                    disabledBackgroundColor:
                                        Colors.transparent,
                                    disabledForegroundColor:
                                        AppColors.textMuted,
                                    shadowColor: Colors.transparent,
                                    elevation: 0,
                                    shape: const StadiumBorder(),
                                  ),
                                  onPressed: (isAllFilled && !_isSubmitting)
                                      ? _verifyOtp
                                      : null,
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Verify & Proceed',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      SizedBox(width: 8),
                                      Icon(Icons.arrow_forward, size: 18),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),

                              const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.verified_user_outlined,
                                    size: 14,
                                    color: AppColors.textSecondary,
                                  ),
                                  SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      'Direct encrypted authentication',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                      ),
                    ),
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
