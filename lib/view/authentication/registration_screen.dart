import 'package:flutter/material.dart';
import '../../constants/app_colors.dart';
import '../../services/auth_service.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';

/// US-08: Registration – User Account Sign-Up Screen (Swiss / Gemini Light Monochrome)
class RegistrationScreen extends StatefulWidget {
  final VoidCallback onToSignIn;
  final Function(String fullName, String email, String phone, String password)
      onRegistrationSuccess;
  final Future<String?> Function(
    String fullName,
    String email,
    String phone,
    String password,
  )? onRegister;

  const RegistrationScreen({
    super.key,
    required this.onToSignIn,
    required this.onRegistrationSuccess,
    this.onRegister,
  });

  @override
  State<RegistrationScreen> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends State<RegistrationScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool _isPasswordVisible = false;
  bool _isSubmitting = false;
  String? _errorMessage;

  Future<void> _validateAndSubmit() async {
    if (_isSubmitting) {
      return;
    }
    setState(() {
      _errorMessage = null;
    });

    final name = _nameController.text.trim();
    final email = _emailController.text.trim();
    final normalizedPhone =
        AuthService.normalizeNepaliPhone(_phoneController.text);
    final password = _passwordController.text;

    if (name.isEmpty) {
      setState(() {
        _errorMessage = 'Full Name is required.';
      });
      return;
    }

    if (!AuthService.isValidEmail(email)) {
      setState(() {
        _errorMessage = 'Please enter a valid email address.';
      });
      return;
    }

    if (normalizedPhone == null) {
      setState(() {
        _errorMessage =
            'Please enter a valid 10-digit Nepali mobile number (starts with 98 or 97).';
      });
      return;
    }

    if (password.length < 6) {
      setState(() {
        _errorMessage = 'Password must be at least 6 characters.';
      });
      return;
    }

    if (widget.onRegister != null) {
      setState(() {
        _isSubmitting = true;
      });
      try {
        final error = await widget.onRegister!(
          name,
          email,
          normalizedPhone,
          password,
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
    widget.onRegistrationSuccess(name, email, normalizedPhone, password);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Widget _buildFieldLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 2),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: AppColors.textOnVariant,
        ),
      ),
    );
  }

  InputDecoration _buildPillInputDecoration({
    required String hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final pillBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: AppColors.hairline),
    );

    return InputDecoration(
      isDense: true,
      hintText: hintText,
      hintStyle: const TextStyle(
        fontSize: 14,
        color: AppColors.textMuted,
      ),
      prefixIcon: prefixIcon,
      prefixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 0),
      suffixIcon: suffixIcon,
      suffixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 0),
      filled: true,
      fillColor: AppColors.surfaceLow,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      border: pillBorder,
      enabledBorder: pillBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surfacePure,
      body: AuroraBackground(
        child: SafeArea(
        child: Column(
          children: [
            // Modern top bar with circular back button & WAKIL pill badge
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: IconButton(
                      key: const Key('registration_back_button'),
                      onPressed: widget.onToSignIn,
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        backgroundColor: AppColors.surfacePure,
                        foregroundColor: AppColors.textPrimary,
                        shape: const CircleBorder(
                          side: BorderSide(color: AppColors.hairline),
                        ),
                      ),
                      icon: const Icon(Icons.arrow_back, size: 19),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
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
                            fontWeight: FontWeight.w700,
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

            // Scrollable Registration Form
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: FadeSlideIn(
                      child: GlassPanel(
                        padding: const EdgeInsets.all(18),
                        radius: 28,
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Create Account',
                          key: Key('registration_title'),
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.7,
                            height: 30 / 26,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Get instant legal reference and document guidance',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w400,
                            color: AppColors.textSecondary,
                            height: 18 / 13,
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Full Name
                        _buildFieldLabel('Full Name'),
                        TextFormField(
                          key: const Key('registration_name_input'),
                          controller: _nameController,
                          style: const TextStyle(
                            fontSize: 15,
                            color: AppColors.textPrimary,
                          ),
                          decoration: _buildPillInputDecoration(
                            hintText: 'e.g. Bhugol Gautam',
                            prefixIcon: const Padding(
                              padding: EdgeInsets.only(left: 14, right: 8),
                              child: Icon(
                                Icons.person_outline,
                                size: 19,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Email Address
                        _buildFieldLabel('Email Address'),
                        TextFormField(
                          key: const Key('registration_email_input'),
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          style: const TextStyle(
                            fontSize: 15,
                            color: AppColors.textPrimary,
                          ),
                          decoration: _buildPillInputDecoration(
                            hintText: 'name@example.com',
                            prefixIcon: const Padding(
                              padding: EdgeInsets.only(left: 14, right: 8),
                              child: Icon(
                                Icons.mail_outline,
                                size: 19,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Nepali Mobile Number with +977 pill prefix
                        _buildFieldLabel('Mobile Number'),
                        TextFormField(
                          key: const Key('registration_phone_input'),
                          controller: _phoneController,
                          keyboardType: TextInputType.phone,
                          style: const TextStyle(
                            fontSize: 15,
                            color: AppColors.textPrimary,
                          ),
                          decoration: _buildPillInputDecoration(
                            hintText: '98XXXXXXXX',
                            prefixIcon: Padding(
                              padding: const EdgeInsets.only(left: 8, right: 8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.surfaceHigh,
                                  borderRadius: BorderRadius.circular(9999),
                                ),
                                child: const Text(
                                  '+977',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Password with visibility toggle
                        _buildFieldLabel('Password'),
                        TextFormField(
                          key: const Key('registration_password_input'),
                          controller: _passwordController,
                          obscureText: !_isPasswordVisible,
                          style: const TextStyle(
                            fontSize: 15,
                            color: AppColors.textPrimary,
                          ),
                          decoration: _buildPillInputDecoration(
                            hintText: 'Minimum 6 characters',
                            prefixIcon: const Padding(
                              padding: EdgeInsets.only(left: 14, right: 8),
                              child: Icon(
                                Icons.lock_outline,
                                size: 19,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            suffixIcon: Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: IconButton(
                                key: const Key('registration_password_toggle'),
                                tooltip: _isPasswordVisible
                                    ? 'Hide password'
                                    : 'Show password',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 36,
                                  minHeight: 36,
                                ),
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
                        ),

                        if (_errorMessage != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.errorContainer,
                              borderRadius: BorderRadius.circular(14),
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
                                    key: const Key('registration_error_message'),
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

                        const SizedBox(height: 14),
                        PressableScale(
                          onTap: _isSubmitting ? null : _validateAndSubmit,
                          child: Container(
                            height: 54,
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
                              key: const Key('registration_submit_button'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                foregroundColor: AppColors.surfacePure,
                                shadowColor: Colors.transparent,
                                elevation: 0,
                                shape: const StadiumBorder(),
                              ),
                              onPressed:
                                  _isSubmitting ? null : _validateAndSubmit,
                              child: const Text(
                                'Create Account',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),

                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            const Text(
                              'Already have an account? ',
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                            InkWell(
                              key: const Key('to_signin_button'),
                              borderRadius: BorderRadius.circular(6),
                              onTap: widget.onToSignIn,
                              child: const Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Text(
                                  'Sign In',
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
                      ],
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
