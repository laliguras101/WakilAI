import 'package:flutter/material.dart';
import '../../constants/app_colors.dart';
import '../../services/auth_service.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';
import 'widgets/social_media_card.dart';

/// US-04, US-05, US-06, US-07: Authentication Sign-In Screen
class LoginScreen extends StatefulWidget {
  final VoidCallback onToRegistration;
  final VoidCallback onToForgotPassword;
  final Function(String email) onLoginSuccess;
  final VoidCallback onSkipAuth;
  final bool initialRememberDevice;
  final ValueChanged<bool>? onRememberDeviceChanged;
  final Future<String?> Function(
    String identifier,
    String password,
    bool rememberDevice,
  )? onAuthenticate;
  final Future<String?> Function()? onGoogleAuthenticate;

  const LoginScreen({
    super.key,
    required this.onToRegistration,
    required this.onToForgotPassword,
    required this.onLoginSuccess,
    required this.onSkipAuth,
    this.initialRememberDevice = true,
    this.onRememberDeviceChanged,
    this.onAuthenticate,
    this.onGoogleAuthenticate,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _identifierController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _isPasswordVisible = false;
  bool _isSubmitting = false;
  late bool _rememberDevice;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _rememberDevice = widget.initialRememberDevice;
  }

  @override
  void didUpdateWidget(covariant LoginScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialRememberDevice != widget.initialRememberDevice) {
      _rememberDevice = widget.initialRememberDevice;
    }
  }

  Future<void> _handleSignIn() async {
    if (_isSubmitting) {
      return;
    }
    final input = _identifierController.text.trim();
    final password = _passwordController.text;

    if (input.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter your email or Nepali mobile number.';
      });
      return;
    }

    final isEmail = AuthService.isValidEmail(input);
    final normalizedPhone = AuthService.normalizeNepaliPhone(input);
    if (!isEmail && normalizedPhone == null) {
      final stripped = input.replaceAll(RegExp(r'[\s\-()+]'), '');
      final looksLikePhone =
          stripped.isNotEmpty && RegExp(r'^\d+$').hasMatch(stripped);
      setState(() {
        _errorMessage = looksLikePhone
            ? 'Please enter a valid 10-digit Nepali mobile number (starts with 98 or 97).'
            : 'Please enter a valid email address or Nepali mobile number.';
      });
      return;
    }

    if (password.length < 6) {
      setState(() {
        _errorMessage = 'Password must be at least 6 characters.';
      });
      return;
    }

    if (_errorMessage != null) {
      setState(() {
        _errorMessage = null;
      });
    }

    widget.onRememberDeviceChanged?.call(_rememberDevice);
    if (widget.onAuthenticate != null) {
      setState(() {
        _isSubmitting = true;
      });
      try {
        final error = await widget.onAuthenticate!(
          input,
          password,
          _rememberDevice,
        );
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
    widget.onLoginSuccess(input);
  }

  Future<void> _handleGoogleSignIn() async {
    if (_isSubmitting) {
      return;
    }
    if (_errorMessage != null) {
      setState(() {
        _errorMessage = null;
      });
    }
    widget.onRememberDeviceChanged?.call(_rememberDevice);
    if (widget.onGoogleAuthenticate != null) {
      setState(() {
        _isSubmitting = true;
      });
      try {
        final error = await widget.onGoogleAuthenticate!();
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
    widget.onLoginSuccess('citizen.google@wakil.ai');
  }

  void _toggleRememberDevice(bool? value) {
    final nextValue = value ?? widget.initialRememberDevice;
    setState(() {
      _rememberDevice = nextValue;
    });
    widget.onRememberDeviceChanged?.call(nextValue);
  }

  InputDecoration _buildFieldDecoration({
    required String hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: AppColors.hairline),
    );

    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(
        fontSize: 14,
        color: AppColors.textMuted,
      ),
      filled: true,
      fillColor: AppColors.surfaceLow,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(
          color: AppColors.accent,
          width: 1.6,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _identifierController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isCompact = MediaQuery.sizeOf(context).height < 700;
    return Scaffold(
      backgroundColor: AppColors.surfacePure,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          key: const Key('login_back_button'),
          icon: const Icon(Icons.arrow_back, color: AppColors.textPrimary),
          onPressed: () => Navigator.maybePop(context),
        ),
      ),
      body: AuroraBackground(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isCompact) const SizedBox(height: 4),
                    FadeSlideIn(
                      child: Center(
                        child: Container(
                          padding: EdgeInsets.all(isCompact ? 6 : 10),
                          decoration: BoxDecoration(
                            color: AppColors.surfacePure.withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(26),
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.accent.withValues(alpha: 0.16),
                                blurRadius: 36,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          child: WakilLogo(size: isCompact ? 40 : 60),
                        ),
                      ),
                    ),
                    SizedBox(height: isCompact ? 8 : 18),
                    const FadeSlideIn(
                      delay: Duration(milliseconds: 80),
                      child: Text(
                        'Welcome to Wakil',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 27,
                          height: 32 / 27,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.8,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    SizedBox(height: isCompact ? 4 : 8),
                    const FadeSlideIn(
                      delay: Duration(milliseconds: 130),
                      child: Text(
                        'Sign in to access your legal queries and saved statutes',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          height: 21 / 14,
                          fontWeight: FontWeight.w400,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    SizedBox(height: isCompact ? 12 : 26),
                    FadeSlideIn(
                      delay: const Duration(milliseconds: 190),
                      child: GlassPanel(
                        padding: EdgeInsets.all(isCompact ? 12 : 18),
                        radius: 28,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // US-04: Email / Phone Input
                            const Text(
                              'Email or Mobile (+977)',
                              style: TextStyle(
                                fontSize: 13,
                                height: 18 / 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextFormField(
                              key: const Key('email_phone_input'),
                              controller: _identifierController,
                              keyboardType: TextInputType.emailAddress,
                              style: const TextStyle(
                                fontSize: 15,
                                color: AppColors.textPrimary,
                              ),
                              decoration: _buildFieldDecoration(
                                hintText: 'name@example.com or 98XXXXXXXX',
                                prefixIcon: const Icon(
                                  Icons.alternate_email,
                                  size: 19,
                                  color: AppColors.textMuted,
                                ),
                              ),
                            ),
                            SizedBox(height: isCompact ? 10 : 16),

                            // US-04 & US-05: Password Input with Toggle
                            const Text(
                              'Password',
                              style: TextStyle(
                                fontSize: 13,
                                height: 18 / 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextFormField(
                              key: const Key('password_input'),
                              controller: _passwordController,
                              obscureText: !_isPasswordVisible,
                              style: const TextStyle(
                                fontSize: 15,
                                color: AppColors.textPrimary,
                              ),
                              decoration: _buildFieldDecoration(
                                hintText: '••••••••',
                                prefixIcon: const Icon(
                                  Icons.lock_outline,
                                  size: 19,
                                  color: AppColors.textMuted,
                                ),
                                suffixIcon: IconButton(
                                  key: const Key('password_visibility_toggle'),
                                  tooltip: _isPasswordVisible
                                      ? 'Hide password'
                                      : 'Show password',
                                  icon: Icon(
                                    _isPasswordVisible
                                        ? Icons.visibility
                                        : Icons.visibility_off,
                                    size: 20,
                                    color: AppColors.textSecondary,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _isPasswordVisible = !_isPasswordVisible;
                                    });
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),

                            // US-07: Remember Device Checkbox & Forgot Password
                            Row(
                              mainAxisAlignment:
                                  MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Checkbox(
                                        key: const Key(
                                          'remember_device_checkbox',
                                        ),
                                        value: _rememberDevice,
                                        activeColor: AppColors.ink,
                                        checkColor: AppColors.surfacePure,
                                        side: const BorderSide(
                                          color: AppColors.textMuted,
                                          width: 1.5,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        onChanged: _toggleRememberDevice,
                                      ),
                                      Flexible(
                                        child: GestureDetector(
                                          onTap: () => _toggleRememberDevice(
                                            !_rememberDevice,
                                          ),
                                          child: const Text(
                                            'Remember Device',
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: AppColors.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  key: const Key('forgot_password_button'),
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.accentDeep,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                  ),
                                  onPressed: widget.onToForgotPassword,
                                  child: const Text(
                                    'Forgot password?',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.accentDeep,
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            if (_errorMessage != null)
                              Container(
                                margin:
                                    const EdgeInsets.only(top: 6, bottom: 4),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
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
                                        key: const Key('auth_error_message'),
                                        style: const TextStyle(
                                          color: AppColors.onErrorContainer,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                            SizedBox(height: isCompact ? 6 : 12),
                            // Submit Sign In Button
                            PressableScale(
                              onTap: _isSubmitting ? null : _handleSignIn,
                              child: Container(
                                width: double.infinity,
                                height: isCompact ? 44 : 54,
                                decoration: BoxDecoration(
                                  gradient: AppColors.brandGradient,
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: AppColors.softShadow(
                                    alpha: 0.22,
                                    blur: 24,
                                    y: 10,
                                  ),
                                ),
                                child: ElevatedButton(
                                  key: const Key('sign_in_submit_button'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.transparent,
                                    foregroundColor: AppColors.surfacePure,
                                    shadowColor: Colors.transparent,
                                    elevation: 0,
                                    shape: const StadiumBorder(),
                                  ),
                                  onPressed:
                                      _isSubmitting ? null : _handleSignIn,
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 200),
                                    child: _isSubmitting
                                        ? const SizedBox(
                                            key: ValueKey('signin_loading'),
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: AppColors.surfacePure,
                                            ),
                                          )
                                        : const Text(
                                            'Sign In',
                                            key: ValueKey('signin_label'),
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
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
                    SizedBox(height: isCompact ? 8 : 18),

                    // Divider
                    const FadeSlideIn(
                      delay: Duration(milliseconds: 250),
                      child: Row(
                        children: [
                          Expanded(
                            child: Divider(
                              color: AppColors.outlineVariant,
                              thickness: 1,
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: 12.0),
                            child: Text(
                              'or continue with',
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Divider(
                              color: AppColors.outlineVariant,
                              thickness: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: isCompact ? 8 : 18),

                    FadeSlideIn(
                      delay: const Duration(milliseconds: 300),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // US-06: Google OAuth / Social Sign-In Pill
                          SocialMediaCard(
                            key: const Key('google_signin_button'),
                            label: 'Continue with Google',
                            icon: Icons.account_circle,
                            onTap: _handleGoogleSignIn,
                          ),
                          SizedBox(height: isCompact ? 8 : 12),

                          // US-07: Skip Auth (Test Mode)
                          SizedBox(
                            width: double.infinity,
                            height: isCompact ? 42 : 48,
                            child: OutlinedButton(
                              key: const Key('skip_auth_test_mode_button'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.textSecondary,
                                side: const BorderSide(
                                  color: AppColors.outlineVariant,
                                  width: 1,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: widget.onSkipAuth,
                              child: const Text(
                                'Skip Auth (Test Mode)',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(height: isCompact ? 10 : 20),

                          // Navigation to Sign Up (US-08)
                          Wrap(
                            alignment: WrapAlignment.center,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              const Text(
                                "Don't have an account? ",
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                              InkWell(
                                key: const Key('to_signup_button'),
                                borderRadius: BorderRadius.circular(6),
                                onTap: widget.onToRegistration,
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    'Sign up',
                                    style: TextStyle(
                                      color: AppColors.accentDeep,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: isCompact ? 10 : 18),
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
                          SizedBox(height: isCompact ? 8 : 20),
                        ],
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
  }
}
