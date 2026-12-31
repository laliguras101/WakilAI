import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'firebase_options.dart';
import 'services/services.dart';
import 'theme/wakil_theme.dart';
import 'view/authentication/login_screen.dart';
import 'view/authentication/otp_verification_screen.dart';
import 'view/authentication/password_recovery_screen.dart';
import 'view/authentication/registration_screen.dart';
import 'view/dashboard/admin_workspace_screen.dart';
import 'view/dashboard/main_workspace_screen.dart';
import 'view/onboarding/splash_screen.dart';
import 'view/widgets/app_update_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ]);
  FirebaseOptions? firebaseOptions;
  try {
    firebaseOptions = DefaultFirebaseOptions.currentPlatform;
  } on UnsupportedError {
    firebaseOptions = null;
  }
  await FirebaseBootstrap.initializeSafely(options: firebaseOptions);
  // Find a reachable backend in the background; services resolve the active
  // URL dynamically so chat works on emulator, USB (adb reverse), or Wi-Fi.
  unawaited(BackendDiscovery.discover());
  runApp(const WakilApp());
}

enum AppRouteState {
  splash,
  login,
  registration,
  otpVerification,
  passwordRecovery,
  adminWorkspace,
  mainWorkspace,
}

class WakilApp extends StatefulWidget {
  final AppRouteState initialRoute;
  final AuthService? authService;
  final ChatHistoryService? chatHistoryService;
  final DictationService? dictationService;

  const WakilApp({
    super.key,
    this.initialRoute = AppRouteState.splash,
    this.authService,
    this.chatHistoryService,
    this.dictationService,
  });

  @override
  State<WakilApp> createState() => _WakilAppState();
}

class _WakilAppState extends State<WakilApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final AppUpdateService _appUpdateService = AppUpdateService();
  bool _updateCheckScheduled = false;
  late final AuthService _authService;
  late final ChatHistoryService _chatHistoryService;
  late final bool _ownsAuthService;
  late AppRouteState _currentRoute;
  late bool _rememberDevice;
  bool _hasAcceptedDisclaimer = false;
  String _preferredLanguage = 'EN';
  String _userIdentifier = 'citizen@wakil.gov.np';
  String _registeredPhone = '+977 9841234567';
  String? _activeVerificationId;
  Future<void> _pendingAuthTask = Future<void>.value();
  Future<bool>? _pendingDisclaimerCheck;
  int _languageSessionGeneration = 0;

  @override
  void initState() {
    super.initState();
    _ownsAuthService = widget.authService == null;
    final isWidgetTestBinding = WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
    _chatHistoryService =
        widget.chatHistoryService ??
        (isWidgetTestBinding
            ? ChatHistoryService.localFallback()
            : ChatHistoryService());
    _authService =
        widget.authService ??
        (isWidgetTestBinding
            ? AuthService.localFallback(
                preferredLanguageResolver:
                    _chatHistoryService.loadLocalPreferredLanguage,
              )
            : AuthService(
                preferredLanguageResolver:
                    _chatHistoryService.loadLocalPreferredLanguage,
              ));
    _currentRoute = widget.initialRoute;
    _rememberDevice = _authService.sessionService.rememberDeviceEnabled;
    if (widget.initialRoute == AppRouteState.splash) {
      _runBackground(_restoreRememberedSessionIfSplash);
    } else if (widget.initialRoute == AppRouteState.mainWorkspace) {
      _runBackground(() => _loadPreferredLanguageFor(_workspaceUserId));
    }
  }

  @override
  void dispose() {
    if (_ownsAuthService) {
      unawaited(_pendingAuthTask.whenComplete(() => _authService.dispose()));
    }
    super.dispose();
  }

  void _runBackground(Future<void> Function() action) {
    _pendingAuthTask = _pendingAuthTask.then((_) async {
      try {
        await action();
      } catch (error) {
        debugPrint('Wakil background auth/session task warning: $error');
      }
    });
    unawaited(_pendingAuthTask);
  }

  Future<void> _restoreRememberedSessionIfSplash() async {
    final disclaimerStateFuture = _authService.sessionService
        .readDisclaimerAcceptanceState();
    _pendingDisclaimerCheck = disclaimerStateFuture.then(
      (state) => state == true,
    );
    final disclaimerState = await disclaimerStateFuture;
    final acceptedDisclaimer = disclaimerState == true;
    final explicitlyDeclinedDisclaimer = disclaimerState == false;
    final restored = await _authService.restoreSession();
    if (!mounted) {
      return;
    }
    final record = restored?.session;
    final syncedRememberDevice =
        _authService.sessionService.rememberDeviceEnabled;
    if (record != null &&
        record.rememberDevice &&
        !explicitlyDeclinedDisclaimer &&
        _currentRoute == AppRouteState.splash) {
      setState(() {
        _hasAcceptedDisclaimer = acceptedDisclaimer;
        _rememberDevice = record.rememberDevice;
      });
      _routeToWorkspace(record.identifier);
    } else if (_currentRoute == AppRouteState.splash) {
      setState(() {
        _hasAcceptedDisclaimer = acceptedDisclaimer;
        if (_rememberDevice != syncedRememberDevice) {
          _rememberDevice = syncedRememberDevice;
        }
      });
    } else if (_rememberDevice != syncedRememberDevice &&
        _currentRoute != AppRouteState.login) {
      setState(() {
        _rememberDevice = syncedRememberDevice;
      });
    }
  }

  String get _workspaceUserId {
    final rawUid =
        _authService.currentUser?.uid ??
        _authService.sessionService.activeSession?.userId;
    if (rawUid != null && rawUid.trim().isNotEmpty) {
      return ChatHistoryService.sanitizeId(rawUid);
    }
    return ChatHistoryService.deterministicUidFor(_userIdentifier);
  }

  Future<void> _loadPreferredLanguageFor(String userId) async {
    final generation = _languageSessionGeneration;
    final saved = await _chatHistoryService.loadPreferredLanguage(userId);
    if (!mounted ||
        _languageSessionGeneration != generation ||
        _currentRoute != AppRouteState.mainWorkspace ||
        saved == null) {
      return;
    }
    final normalized = ChatHistoryService.normalizeLanguageCode(saved);
    if (normalized != _preferredLanguage) {
      setState(() {
        _preferredLanguage = normalized;
      });
    }
  }

  void _handleSignOut() {
    _languageSessionGeneration++;
    setState(() {
      _preferredLanguage = 'EN';
      _currentRoute = AppRouteState.login;
    });
    unawaited(BackendDiscovery.setRolePolicy(isAdmin: false));
    unawaited(PushNotificationService.instance.unregisterOnSignOut());
    _runBackground(() => _authService.signOut());
  }

  void _routeToWorkspace(String identifier) {
    final isAdmin = _authService.roleRoutingService.isAdminIdentifier(
      identifier,
    );
    unawaited(BackendDiscovery.setRolePolicy(isAdmin: isAdmin, reprobe: true));
    BackendDiscovery.startActivenessListener();
    if (!WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding')) {
      BackendDiscovery.startNetworkChangeListener();
    }
    setState(() {
      _userIdentifier = identifier;
      _currentRoute = isAdmin
          ? AppRouteState.adminWorkspace
          : AppRouteState.mainWorkspace;
    });
    if (!WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding')) {
      unawaited(PushNotificationService.instance.initForSignedInUser());
    }
    if (!isAdmin) {
      _runBackground(() => _loadPreferredLanguageFor(_workspaceUserId));
    }
    _scheduleAutoUpdateCheck();
  }

  void _scheduleAutoUpdateCheck() {
    if (_updateCheckScheduled) return;
    final isWidgetTestBinding = WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
    if (isWidgetTestBinding) return;
    _updateCheckScheduled = true;
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
      try {
        final info = await _appUpdateService.checkForUpdate(
          respectDismissed: true,
        );
        if (info == null || !mounted) return;
        final navCtx = _navigatorKey.currentContext;
        if (navCtx == null || !navCtx.mounted) return;
        await showAppUpdateDialog(navCtx, info, service: _appUpdateService);
      } catch (_) {}
    }());
  }

  void _applyAuthSuccess(AuthResult result) {
    final user = result.user;
    final identifier = user?.identifier ?? _userIdentifier;
    final destination =
        result.destination ??
        _authService.roleRoutingService.destinationForIdentifier(identifier);
    final isAdmin = destination == WorkspaceDestination.adminWorkspace;
    unawaited(BackendDiscovery.setRolePolicy(isAdmin: isAdmin, reprobe: true));
    BackendDiscovery.startActivenessListener();
    if (!WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding')) {
      BackendDiscovery.startNetworkChangeListener();
    }
    setState(() {
      _userIdentifier = identifier;
      _rememberDevice = _authService.sessionService.rememberDeviceEnabled;
      _currentRoute = isAdmin
          ? AppRouteState.adminWorkspace
          : AppRouteState.mainWorkspace;
    });
    if (!WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding')) {
      unawaited(PushNotificationService.instance.initForSignedInUser());
    }
    if (!isAdmin) {
      _runBackground(() => _loadPreferredLanguageFor(_workspaceUserId));
    }
    _scheduleAutoUpdateCheck();
  }

  void _handleAuthenticatedNavigation(
    String identifier, {
    required String authProvider,
  }) {
    final rememberDevice = _rememberDevice;
    _routeToWorkspace(identifier);
    final cleanId = identifier.trim();
    if (cleanId.isEmpty) {
      return;
    }
    _runBackground(() async {
      if (_authService.currentUser?.identifier.toLowerCase() ==
              cleanId.toLowerCase() &&
          _authService.sessionService.isAuthenticated &&
          _authService.sessionService.activeSession?.rememberDevice ==
              rememberDevice) {
        return;
      }
      final role = _authService.roleRoutingService.resolveRoleSync(cleanId);
      final isEmail = AuthService.isValidEmail(cleanId);
      final normalizedPhone = AuthService.normalizeNepaliPhone(cleanId);
      await _authService.sessionService.saveSession(
        userId: 'wakil_${cleanId.toLowerCase()}',
        identifier: cleanId,
        email: isEmail ? cleanId : null,
        phoneNumber: normalizedPhone,
        role: role,
        authProvider: authProvider,
        rememberDevice: rememberDevice,
      );
    });
  }

  void _enterTestMode([String identifier = 'test_mode_user']) {
    _routeToWorkspace(identifier);
    _runBackground(() => _authService.enterTestMode(identifier: identifier));
  }

  ThemeData _buildTheme() => WakilTheme.light();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      title: 'Wakil - Legal Intelligence',
      theme: _buildTheme(),
      home: AnimatedSwitcher(
        duration: WakilMotion.pageTransition,
        reverseDuration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          fit: StackFit.expand,
          children: <Widget>[
            for (final prev in previousChildren) IgnorePointer(child: prev),
            ?currentChild,
          ],
        ),
        transitionBuilder: (child, animation) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.035),
                end: Offset.zero,
              ).animate(curved),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.985, end: 1).animate(curved),
                child: child,
              ),
            ),
          );
        },
        child: KeyedSubtree(
          key: ValueKey<AppRouteState>(_currentRoute),
          child: _buildCurrentScreen(),
        ),
      ),
    );
  }

  Widget _buildCurrentScreen() {
    switch (_currentRoute) {
      case AppRouteState.splash:
        return SplashScreen(
          hasAcceptedDisclaimer: _hasAcceptedDisclaimer,
          checkDisclaimerAccepted: () async {
            final accepted =
                await (_pendingDisclaimerCheck ??
                    _authService.sessionService.hasAcceptedDisclaimer());
            if (mounted && accepted != _hasAcceptedDisclaimer) {
              setState(() {
                _hasAcceptedDisclaimer = accepted;
              });
            }
            return accepted;
          },
          onContinueToAuth: () {
            setState(() {
              _hasAcceptedDisclaimer = true;
              _currentRoute = AppRouteState.login;
            });
            _runBackground(
              () => _authService.sessionService.setDisclaimerAccepted(true),
            );
          },
          onSkipAuth: () {
            _enterTestMode();
          },
        );

      case AppRouteState.login:
        return LoginScreen(
          initialRememberDevice: _rememberDevice,
          onRememberDeviceChanged: (value) {
            _rememberDevice = value;
          },
          onToRegistration: () {
            setState(() {
              _currentRoute = AppRouteState.registration;
            });
          },
          onToForgotPassword: () {
            setState(() {
              _currentRoute = AppRouteState.passwordRecovery;
            });
          },
          onAuthenticate: (identifier, password, rememberDevice) async {
            final result = await _authService.signInWithIdentifierAndPassword(
              identifier: identifier,
              password: password,
              rememberDevice: rememberDevice,
            );
            if (!result.isSuccess) {
              return result.message ?? 'Sign in failed.';
            }
            if (mounted) {
              _applyAuthSuccess(result);
            }
            return null;
          },
          onGoogleAuthenticate: () async {
            final result = await _authService.signInWithGoogle(
              rememberDevice: _rememberDevice,
            );
            if (!result.isSuccess) {
              return result.message ?? 'Google sign-in failed.';
            }
            if (mounted) {
              _applyAuthSuccess(result);
            }
            return null;
          },
          onLoginSuccess: (email) {
            _handleAuthenticatedNavigation(
              email,
              authProvider: email == 'citizen.google@wakil.ai'
                  ? 'google.com'
                  : 'password',
            );
          },
          onSkipAuth: () {
            _enterTestMode();
          },
        );

      case AppRouteState.registration:
        return RegistrationScreen(
          onToSignIn: () {
            setState(() {
              _currentRoute = AppRouteState.login;
            });
          },
          onRegister: (fullName, email, phone, password) async {
            final result = await _authService.registerWithDetails(
              fullName: fullName,
              email: email,
              phoneNumber: phone,
              password: password,
            );
            if (!result.isSuccess) {
              return result.message ?? 'Registration failed.';
            }
            if (mounted) {
              setState(() {
                _registeredPhone = result.user?.phoneNumber ?? phone;
                _userIdentifier = result.user?.identifier ?? email;
                _activeVerificationId = result.verificationId;
                _currentRoute = AppRouteState.otpVerification;
              });
            }
            return null;
          },
          onRegistrationSuccess: (fullName, email, phone, password) {
            setState(() {
              _registeredPhone = phone;
              _userIdentifier = email;
              _currentRoute = AppRouteState.otpVerification;
            });
          },
        );

      case AppRouteState.otpVerification:
        return OtpVerificationScreen(
          phoneNumber: _registeredPhone,
          onBack: () {
            setState(() {
              _currentRoute = AppRouteState.registration;
            });
          },
          onVerifyOtp: (code) async {
            final result = await _authService.verifyOtp(
              otpCode: code,
              verificationId: _activeVerificationId,
              phoneNumber: _registeredPhone,
              rememberDevice: _rememberDevice,
            );
            if (!result.isSuccess) {
              return result.message ?? 'Invalid 6-digit OTP verification code.';
            }
            if (mounted) {
              _activeVerificationId = null;
              _applyAuthSuccess(result);
            }
            return null;
          },
          onResendCode: () async {
            final dispatch = await _authService.resendOtp(
              phoneNumber: _registeredPhone,
            );
            if (!dispatch.isSuccess) {
              return dispatch.message ?? 'Failed to resend OTP.';
            }
            if (mounted) {
              _activeVerificationId = dispatch.verificationId;
            }
            return null;
          },
          onOtpVerified: () {
            _handleAuthenticatedNavigation(
              _userIdentifier,
              authProvider: 'phone',
            );
          },
        );

      case AppRouteState.passwordRecovery:
        return PasswordRecoveryScreen(
          onBack: () {
            setState(() {
              _currentRoute = AppRouteState.login;
            });
          },
          onVerifyIdentity: (identity) async {
            final result = await _authService.verifyRecoveryIdentity(identity);
            if (!result.isSuccess) {
              return result.message;
            }
            return null;
          },
          onSubmitReset: (identity, newPassword, revokeAllSessions) async {
            final result = await _authService.resetPassword(
              identity: identity,
              newPassword: newPassword,
              revokeAllSessions: revokeAllSessions,
            );
            if (!result.isSuccess) {
              return result.message;
            }
            if (revokeAllSessions && !result.sessionsRevoked) {
              await _authService.sessionService.revokeAllSessions(
                identity: identity,
              );
            }
            if (mounted) {
              setState(() {
                if (revokeAllSessions || result.sessionsRevoked) {
                  _rememberDevice = false;
                }
                _currentRoute = AppRouteState.login;
              });
            }
            return null;
          },
          onResetSuccess: (identity, newPassword, revokeAllSessions) {
            setState(() {
              if (revokeAllSessions) {
                _rememberDevice = false;
              }
              _currentRoute = AppRouteState.login;
            });
          },
        );

      case AppRouteState.adminWorkspace:
        return AdminWorkspaceScreen(
          userEmail: _userIdentifier,
          onSignOut: _handleSignOut,
          onSwitchToChat: () {
            setState(() {
              _currentRoute = AppRouteState.mainWorkspace;
            });
            _runBackground(() => _loadPreferredLanguageFor(_workspaceUserId));
          },
        );

      case AppRouteState.mainWorkspace:
        final canOpenAdmin = _authService.roleRoutingService.isAdminIdentifier(
          _userIdentifier,
        );
        return MainWorkspaceScreen(
          userIdentifier: _userIdentifier,
          userId: _workspaceUserId,
          chatHistoryService: _chatHistoryService,
          dictationService: widget.dictationService,
          initialLanguage: _preferredLanguage,
          onLanguageChanged: (lang) {
            if (mounted) {
              setState(() {
                _preferredLanguage = ChatHistoryService.normalizeLanguageCode(
                  lang,
                );
              });
            }
          },
          onSignOut: _handleSignOut,
          onOpenAdminConsole: canOpenAdmin
              ? () {
                  setState(() {
                    _currentRoute = AppRouteState.adminWorkspace;
                  });
                }
              : null,
        );
    }
  }
}
