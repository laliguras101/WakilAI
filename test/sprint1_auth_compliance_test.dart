import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/main.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/authentication/login_screen.dart';
import 'package:wakil_ai/view/authentication/password_recovery_screen.dart';
import 'package:wakil_ai/view/authentication/registration_screen.dart';
import 'package:wakil_ai/view/onboarding/legal_disclaimer_sheet.dart';

class _SlowKeyValueStore implements SecureKeyValueStore {
  final InMemoryKeyValueStore _inner = InMemoryKeyValueStore();
  final Duration readDelay;

  _SlowKeyValueStore(this.readDelay);

  @override
  Future<String?> read(String key) async {
    await Future<void>.delayed(readDelay);
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) => _inner.write(key, value);

  @override
  Future<void> delete(String key) => _inner.delete(key);

  @override
  Future<void> deleteAll() => _inner.deleteAll();
}

class _SpyAuthService extends AuthService {
  _SpyAuthService({super.sessionService}) : super(forceLocalFallback: true);

  int signInCalls = 0;
  int googleSignInCalls = 0;
  String? lastIdentifier;
  String? lastPassword;
  bool? lastRememberDevice;

  @override
  Future<AuthResult> signInWithIdentifierAndPassword({
    required String identifier,
    required String password,
    bool rememberDevice = true,
  }) {
    signInCalls++;
    lastIdentifier = identifier;
    lastPassword = password;
    lastRememberDevice = rememberDevice;
    return super.signInWithIdentifierAndPassword(
      identifier: identifier,
      password: password,
      rememberDevice: rememberDevice,
    );
  }

  @override
  Future<AuthResult> signInWithGoogle({
    bool rememberDevice = true,
    String? clientId,
    String? serverClientId,
  }) {
    googleSignInCalls++;
    return super.signInWithGoogle(
      rememberDevice: rememberDevice,
      clientId: clientId,
      serverClientId: serverClientId,
    );
  }
}

void main() {
  group('Sprint 1 — US-03 Legal Disclaimer & Consent Persistence', () {
    testWidgets(
      'Checkbox toggles on/off and bilingual label tap toggles consent',
      (WidgetTester tester) async {
        int acceptedCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LegalDisclaimerSheet(
                onAccepted: () => acceptedCount++,
                onSkip: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final checkboxFinder = find.byKey(const Key('consent_checkbox'));
        expect(tester.widget<Checkbox>(checkboxFinder).value, isFalse);

        // Toggle checkbox on -> off
        await tester.tap(checkboxFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkboxFinder).value, isTrue);

        await tester.tap(checkboxFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkboxFinder).value, isFalse);

        // Bilingual label tap toggles on -> off
        final labelFinder = find.textContaining(
          'I understand Wakil provides legal information',
        );
        await tester.tap(labelFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkboxFinder).value, isTrue);

        await tester.tap(labelFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkboxFinder).value, isFalse);
        expect(acceptedCount, 0);
      },
    );

    testWidgets(
      'Unchecked Accept button keeps inactive visual style and shows error banner',
      (WidgetTester tester) async {
        int acceptedCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LegalDisclaimerSheet(
                onAccepted: () => acceptedCount++,
                onSkip: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final acceptButtonFinder = find.byKey(
          const Key('accept_continue_button'),
        );
        AnimatedContainer acceptShell() => tester.widget<AnimatedContainer>(
          find
              .ancestor(of: acceptButtonFinder, matching: find.byType(AnimatedContainer))
              .first,
        );
        ElevatedButton button = tester.widget<ElevatedButton>(
          acceptButtonFinder,
        );
        // Inactive state: flat neutral surface, muted label, no gradient.
        expect(
          (acceptShell().decoration! as BoxDecoration).color,
          AppColors.surfaceHigh,
        );
        expect(
          (acceptShell().decoration! as BoxDecoration).gradient,
          isNull,
        );
        expect(
          button.style?.foregroundColor?.resolve(<WidgetState>{}),
          AppColors.textMuted,
        );

        await tester.tap(acceptButtonFinder);
        await tester.pumpAndSettle();
        expect(
          find.text(
            'You must agree to the Terms & Legal Disclaimer to continue.',
          ),
          findsOneWidget,
        );
        expect(acceptedCount, 0);

        await tester.tap(find.byKey(const Key('consent_checkbox')));
        await tester.pumpAndSettle();
        button = tester.widget<ElevatedButton>(acceptButtonFinder);
        // Active state: brand gradient shell with high-contrast label.
        expect(
          (acceptShell().decoration! as BoxDecoration).gradient,
          AppColors.brandGradient,
        );
        expect(
          button.style?.foregroundColor?.resolve(<WidgetState>{}),
          AppColors.surfacePure,
        );

        await tester.tap(acceptButtonFinder);
        await tester.pumpAndSettle();
        expect(acceptedCount, 1);
      },
    );

    testWidgets(
      'hasAcceptedDisclaimer persists across WakilApp restarts and skips re-showing sheet',
      (WidgetTester tester) async {
        final sharedStore = InMemoryKeyValueStore();
        final auth1 = AuthService.localFallback(
          sessionService: SessionService(store: sharedStore),
        );
        addTearDown(auth1.dispose);

        expect(await auth1.sessionService.hasAcceptedDisclaimer(), isFalse);

        await tester.pumpWidget(
          WakilApp(
            key: const Key('app_run_1'),
            initialRoute: AppRouteState.splash,
            authService: auth1,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('get_started_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('disclaimer_title')), findsOneWidget);

        await tester.tap(find.byKey(const Key('consent_checkbox')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('accept_continue_button')));
        await tester.pumpAndSettle();

        expect(find.text('Welcome to Wakil'), findsOneWidget);
        expect(await auth1.sessionService.hasAcceptedDisclaimer(), isTrue);

        // Simulated restart with fresh AuthService on same persisted store
        final auth2 = AuthService.localFallback(
          sessionService: SessionService(store: sharedStore),
        );
        addTearDown(auth2.dispose);

        await tester.pumpWidget(
          WakilApp(
            key: const Key('app_run_2'),
            initialRoute: AppRouteState.splash,
            authService: auth2,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('splash_emblem')), findsOneWidget);
        await tester.tap(find.byKey(const Key('get_started_button')));
        await tester.pumpAndSettle();

        // Consent already persisted: proceeds directly to LoginScreen
        expect(find.byKey(const Key('disclaimer_title')), findsNothing);
        expect(find.text('Welcome to Wakil'), findsOneWidget);
      },
    );

    testWidgets(
      'Get Started awaits pending disclaimer check on slow storage without showing sheet when already accepted',
      (WidgetTester tester) async {
        final slowStore = _SlowKeyValueStore(const Duration(milliseconds: 200));
        await slowStore.write(SessionService.disclaimerAcceptedKey, 'true');
        final slowAuth = AuthService.localFallback(
          sessionService: SessionService(store: slowStore),
        );
        addTearDown(slowAuth.dispose);

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.splash,
            authService: slowAuth,
          ),
        );
        // Tap Get Started before the 200ms async startup read completes.
        await tester.pump(const Duration(milliseconds: 20));
        await tester.tap(find.byKey(const Key('get_started_button')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('disclaimer_title')), findsNothing);
        expect(find.text('Welcome to Wakil'), findsOneWidget);

        // Allow background restoreSession slow-store reads to finish cleanly.
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'rememberDevice=true with explicit disclaimerAccepted=false stays on Splash and opens LegalDisclaimerSheet',
      (WidgetTester tester) async {
        final store = InMemoryKeyValueStore();
        final sessionWriter = SessionService(store: store);
        expect(await sessionWriter.readDisclaimerAcceptanceState(), isNull);
        expect(await sessionWriter.hasExplicitlyDeclinedDisclaimer(), isFalse);

        await sessionWriter.saveSession(
          userId: 'uid_citizen_declined',
          identifier: 'bhugol.gautam1@gmail.com',
          email: 'bhugol.gautam1@gmail.com',
          role: WakilUserRole.citizen,
          rememberDevice: true,
        );
        await sessionWriter.setDisclaimerAccepted(false);
        expect(await sessionWriter.readDisclaimerAcceptanceState(), isFalse);
        expect(await sessionWriter.hasExplicitlyDeclinedDisclaimer(), isTrue);
        await sessionWriter.dispose();

        final auth = AuthService.localFallback(
          sessionService: SessionService(store: store),
        );
        addTearDown(auth.dispose);

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.splash,
            authService: auth,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('citizen_workspace_screen')), findsNothing);
        expect(find.byKey(const Key('splash_emblem')), findsOneWidget);

        await tester.tap(find.byKey(const Key('get_started_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('disclaimer_title')), findsOneWidget);
      },
    );
  });

  group('Sprint 1 — US-04 Email/Phone & Password Sign-In Wiring', () {
    testWidgets(
      'WakilApp sign-in invokes AuthService for email, +977 phone, and Google Sign-In',
      (WidgetTester tester) async {
        final spyAuth = _SpyAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(spyAuth.dispose);

        await tester.pumpWidget(
          WakilApp(initialRoute: AppRouteState.login, authService: spyAuth),
        );
        await tester.pumpAndSettle();

        // 1. Valid email sign-in
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'WakilPass2026!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.signInCalls, 1);
        expect(spyAuth.lastIdentifier, 'bhugol.gautam1@gmail.com');
        expect(spyAuth.currentUser?.identifier, 'bhugol.gautam1@gmail.com');
        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);

        // Sign out back to login
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();

        // 2. Normalized Nepali phone sign-in
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          '+977 984-1234567',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'WakilPass2026!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.signInCalls, 2);
        expect(spyAuth.currentUser?.phoneNumber, '+9779841234567');
        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);

        // Sign out back to login
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();

        // 3. Google Sign-In invokes AuthService.signInWithGoogle
        await tester.tap(find.byKey(const Key('google_signin_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.googleSignInCalls, 1);
        expect(spyAuth.currentUser?.identifier, 'citizen.google@wakil.ai');
        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);
      },
    );

    testWidgets(
      'Invalid identifier formats, short password, and wrong password surface auth_error_message without navigating',
      (WidgetTester tester) async {
        final spyAuth = _SpyAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(spyAuth.dispose);

        // Seed a registered account in local fallback so wrong-password is enforced
        await spyAuth.registerWithDetails(
          fullName: 'Bhugol Gautam',
          email: 'bhugol.gautam1@gmail.com',
          phoneNumber: '9841234567',
          password: 'CorrectPassword1!',
        );
        await spyAuth.verifyOtp(otpCode: '742918');
        await spyAuth.signOut();

        await tester.pumpWidget(
          WakilApp(initialRoute: AppRouteState.login, authService: spyAuth),
        );
        await tester.pumpAndSettle();

        // Empty identifier
        await tester.enterText(find.byKey(const Key('email_phone_input')), '   ');
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'ValidPass123',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('auth_error_message')), findsOneWidget);
        expect(spyAuth.signInCalls, 0);

        // Invalid email format
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'bad-email',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(
          find.text('Please enter a valid email address or Nepali mobile number.'),
          findsOneWidget,
        );
        expect(spyAuth.signInCalls, 0);

        // Invalid Nepali phone format
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          '12345',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('valid 10-digit Nepali mobile number'),
          findsOneWidget,
        );
        expect(spyAuth.signInCalls, 0);

        // Short password
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          '9841234567',
        );
        await tester.enterText(find.byKey(const Key('password_input')), '123');
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(
          find.text('Password must be at least 6 characters.'),
          findsOneWidget,
        );
        expect(spyAuth.signInCalls, 0);

        // Wrong password for registered account
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'WrongPassword99',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.signInCalls, 1);
        expect(find.byKey(const Key('auth_error_message')), findsOneWidget);
        expect(find.textContaining('Incorrect password'), findsOneWidget);
        expect(find.text('Welcome to Wakil'), findsOneWidget);
        expect(spyAuth.currentUser, isNull);
      },
    );

    testWidgets(
      'Routes Admin (@wakil.gov.np / admin) and Citizen identifiers via AuthResult.destination',
      (WidgetTester tester) async {
        final auth = AuthService.localFallback();
        addTearDown(auth.dispose);

        await tester.pumpWidget(
          WakilApp(initialRoute: AppRouteState.login, authService: auth),
        );
        await tester.pumpAndSettle();

        // Official @wakil.gov.np non-admin-substring address still routes to Admin
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'officer@wakil.gov.np',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'OfficerPass123!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('admin_workspace_screen')), findsOneWidget);
        expect(find.textContaining('officer@wakil.gov.np'), findsOneWidget);

        await tester.tap(find.byKey(const Key('admin_sign_out_button')));
        await tester.pumpAndSettle();

        // Phone citizen routes to Citizen workspace
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          '9841234567',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'CitizenPass123!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);
      },
    );

    testWidgets(
      'AuthService.isValidEmail rejects consecutive dots and leading/trailing dots',
      (WidgetTester tester) async {
        expect(AuthService.isValidEmail('a@b..c'), isFalse);
        expect(AuthService.isValidEmail('a..b@c.com'), isFalse);
        expect(AuthService.isValidEmail('.a@b.com'), isFalse);
        expect(AuthService.isValidEmail('a.@b.com'), isFalse);
        expect(AuthService.isValidEmail('a@.b.com'), isFalse);
        expect(AuthService.isValidEmail('a@b.com.'), isFalse);
        expect(AuthService.isValidEmail('bhugol.gautam1@gmail.com'), isTrue);
        expect(AuthService.isValidEmail('admin.bhugol@wakil.gov.np'), isTrue);

        final spyAuth = _SpyAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(spyAuth.dispose);

        await tester.pumpWidget(
          WakilApp(initialRoute: AppRouteState.login, authService: spyAuth),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'a@b..c',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'ValidPass123!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('auth_error_message')), findsOneWidget);
        expect(spyAuth.signInCalls, 0);
      },
    );
  });

  group('Sprint 1 — US-05 Password Visibility Toggle Tooltips & ObscureText', () {
    void verifyToggleState(
      WidgetTester tester, {
      required Key toggleKey,
      required Key fieldKey,
      required bool expectedObscured,
    }) {
      final iconButton = tester.widget<IconButton>(find.byKey(toggleKey));
      expect(
        iconButton.tooltip,
        expectedObscured ? 'Show password' : 'Hide password',
      );
      expect(
        find.descendant(
          of: find.byKey(toggleKey),
          matching: find.byIcon(
            expectedObscured ? Icons.visibility_off : Icons.visibility,
          ),
        ),
        findsOneWidget,
      );
      final editableText = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(fieldKey),
          matching: find.byType(EditableText),
        ),
      );
      expect(editableText.obscureText, expectedObscured);
    }

    testWidgets(
      'LoginScreen toggles obscureText, icon, and tooltip cleanly',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: LoginScreen(
              onToRegistration: () {},
              onToForgotPassword: () {},
              onLoginSuccess: (_) {},
              onSkipAuth: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        const toggleKey = Key('password_visibility_toggle');
        const fieldKey = Key('password_input');

        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: false,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );
      },
    );

    testWidgets(
      'RegistrationScreen toggles obscureText, icon, and tooltip cleanly',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: RegistrationScreen(
              onToSignIn: () {},
              onRegistrationSuccess: (_, _, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        const toggleKey = Key('registration_password_toggle');
        const fieldKey = Key('registration_password_input');

        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: false,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );
      },
    );

    testWidgets(
      'PasswordRecoveryScreen toggles obscureText, icon, and tooltip cleanly',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: PasswordRecoveryScreen(
              onBack: () {},
              onResetSuccess: (_, _, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('recovery_identity_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.tap(
          find.byKey(const Key('recovery_verify_identity_button')),
        );
        await tester.pumpAndSettle();

        const toggleKey = Key('recovery_password_toggle');
        const fieldKey = Key('recovery_new_password_input');

        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: false,
        );

        await tester.tap(find.byKey(toggleKey));
        await tester.pumpAndSettle();
        verifyToggleState(
          tester,
          toggleKey: toggleKey,
          fieldKey: fieldKey,
          expectedObscured: true,
        );
      },
    );
  });
}
