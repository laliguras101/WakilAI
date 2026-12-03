import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/main.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/authentication/otp_verification_screen.dart';
import 'package:wakil_ai/view/authentication/password_recovery_screen.dart';
import 'package:wakil_ai/view/authentication/registration_screen.dart';

class _SpyRegistrationAuthService extends AuthService {
  _SpyRegistrationAuthService({
    super.sessionService,
    super.expectedTestOtp,
    this.failPasswordReset = false,
  }) : super(forceLocalFallback: true);

  final bool failPasswordReset;
  int registerCalls = 0;
  int verifyOtpCalls = 0;
  int resendOtpCalls = 0;
  int verifyIdentityCalls = 0;
  int resetPasswordCalls = 0;

  @override
  Future<AuthResult> registerWithDetails({
    required String fullName,
    required String email,
    required String phoneNumber,
    required String password,
    bool sendOtpImmediately = true,
  }) {
    registerCalls++;
    return super.registerWithDetails(
      fullName: fullName,
      email: email,
      phoneNumber: phoneNumber,
      password: password,
      sendOtpImmediately: sendOtpImmediately,
    );
  }

  @override
  Future<AuthResult> verifyOtp({
    required String otpCode,
    String? verificationId,
    String? phoneNumber,
    bool rememberDevice = true,
  }) {
    verifyOtpCalls++;
    return super.verifyOtp(
      otpCode: otpCode,
      verificationId: verificationId,
      phoneNumber: phoneNumber,
      rememberDevice: rememberDevice,
    );
  }

  @override
  Future<OtpDispatchResult> resendOtp({
    required String phoneNumber,
    Duration timeout = AuthService.defaultOtpTimeout,
  }) {
    resendOtpCalls++;
    return super.resendOtp(phoneNumber: phoneNumber, timeout: timeout);
  }

  @override
  Future<PasswordRecoveryVerificationResult> verifyRecoveryIdentity(
    String identity,
  ) {
    verifyIdentityCalls++;
    return super.verifyRecoveryIdentity(identity);
  }

  @override
  Future<PasswordResetResult> resetPassword({
    required String identity,
    required String newPassword,
    bool revokeAllSessions = true,
  }) {
    resetPasswordCalls++;
    if (failPasswordReset) {
      return Future<PasswordResetResult>.value(
        PasswordResetResult(
          isSuccess: false,
          normalizedIdentity: identity,
          sessionsRevoked: false,
          isFallbackMode: true,
          errorCode: 'reset-rejected',
          message: 'Remote password reset rejected.',
        ),
      );
    }
    return super.resetPassword(
      identity: identity,
      newPassword: newPassword,
      revokeAllSessions: revokeAllSessions,
    );
  }
}

// Lightweight Fakes for testing live verifyOtp Firestore profile sync
class _FakeUser extends Fake implements User {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? phoneNumber;
  @override
  final String? displayName;
  @override
  List<UserInfo> get providerData => const <UserInfo>[];

  _FakeUser({
    required this.uid,
    this.email,
    this.phoneNumber,
    this.displayName,
  });

  @override
  Future<void> updatePhoneNumber(PhoneAuthCredential phoneCredential) async {}

  @override
  Future<void> reload() async {}
}

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  final _FakeUser _user;
  _FakeFirebaseAuth(this._user);

  @override
  User? get currentUser => _user;
}

class _InMemoryFirestoreStore {
  final Map<String, Map<String, dynamic>> docs =
      <String, Map<String, dynamic>>{};
}

// ignore: subtype_of_sealed_class
class _FakeDocumentSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  final Map<String, dynamic>? _data;
  _FakeDocumentSnapshot(this._data);

  @override
  bool get exists => _data != null;

  @override
  Map<String, dynamic>? data() => _data;
}

// ignore: subtype_of_sealed_class
class _FakeQuerySnapshot extends Fake
    implements QuerySnapshot<Map<String, dynamic>> {
  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs =>
      const <QueryDocumentSnapshot<Map<String, dynamic>>>[];
}

// ignore: subtype_of_sealed_class
class _FakeQuery extends Fake implements Query<Map<String, dynamic>> {
  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    return _FakeQuerySnapshot();
  }
}

// ignore: subtype_of_sealed_class
class _FakeDocumentReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  final _InMemoryFirestoreStore _store;
  @override
  final String path;

  _FakeDocumentReference(this._store, this.path);

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _FakeCollectionReference(_store, '$path/$collectionPath');
  }

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    return _FakeDocumentSnapshot(_store.docs[path]);
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    _store.docs[path] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    final existing = Map<String, dynamic>.from(_store.docs[path] ?? {});
    data.forEach((key, value) {
      existing[key.toString()] = value;
    });
    _store.docs[path] = existing;
  }
}

// ignore: subtype_of_sealed_class
class _FakeCollectionReference extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  final _InMemoryFirestoreStore _store;
  @override
  final String path;

  _FakeCollectionReference(this._store, this.path);

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) {
    final docId = path ?? 'generated_id';
    return _FakeDocumentReference(_store, '${this.path}/$docId');
  }

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) {
    return _FakeQuery();
  }
}

// ignore: subtype_of_sealed_class
class _FakeFirebaseFirestore extends Fake implements FirebaseFirestore {
  final _InMemoryFirestoreStore store = _InMemoryFirestoreStore();

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _FakeCollectionReference(store, collectionPath);
  }
}

void main() {
  group('Sprint 2 — US-08 Registration & OTP Wiring', () {
    testWidgets(
      'RegistrationScreen aligns email and Nepali phone validation with AuthService',
      (WidgetTester tester) async {
        final submitted = <List<String>>[];
        await tester.pumpWidget(
          MaterialApp(
            home: RegistrationScreen(
              onToSignIn: () {},
              onRegistrationSuccess: (name, email, phone, password) {
                submitted.add(<String>[name, email, phone, password]);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('registration_name_input')),
          'Bhugol Gautam',
        );
        await tester.enterText(
          find.byKey(const Key('registration_password_input')),
          'WakilLegal2026!',
        );

        // Invalid emails rejected by AuthService.isValidEmail
        for (final badEmail in <String>['a@.b', 'user@domain', 'bhugol @gmail.com']) {
          await tester.enterText(
            find.byKey(const Key('registration_email_input')),
            badEmail,
          );
          await tester.enterText(
            find.byKey(const Key('registration_phone_input')),
            '9841234567',
          );
          await tester.tap(find.byKey(const Key('registration_submit_button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('registration_error_message')),
            findsOneWidget,
          );
          expect(
            find.text('Please enter a valid email address.'),
            findsOneWidget,
          );
        }

        // Invalid Nepali phones rejected by AuthService.normalizeNepaliPhone
        await tester.enterText(
          find.byKey(const Key('registration_email_input')),
          'bhugol.gautam1@gmail.com',
        );
        for (final badPhone in <String>['9612345678', '98abcdefgh', '12345']) {
          await tester.enterText(
            find.byKey(const Key('registration_phone_input')),
            badPhone,
          );
          await tester.tap(find.byKey(const Key('registration_submit_button')));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('valid 10-digit Nepali mobile number'),
            findsOneWidget,
          );
        }

        // Valid formats normalized cleanly
        final validFormats = <({String raw, String normalized})>[
          (raw: '9841234567', normalized: '+9779841234567'),
          (raw: '+977 984-1234567', normalized: '+9779841234567'),
          (raw: '009779712345678', normalized: '+9779712345678'),
        ];
        for (final entry in validFormats) {
          await tester.enterText(
            find.byKey(const Key('registration_phone_input')),
            entry.raw,
          );
          await tester.tap(find.byKey(const Key('registration_submit_button')));
          await tester.pumpAndSettle();
          expect(submitted.last[2], entry.normalized);
        }
      },
    );

    testWidgets(
      'WakilApp wires registerWithDetails, duplicate rejection, and OTP verify/resend',
      (WidgetTester tester) async {
        final spyAuth = _SpyRegistrationAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
          expectedTestOtp: '742918',
        );
        addTearDown(spyAuth.dispose);

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.registration,
            authService: spyAuth,
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('registration_name_input')),
          'Bhugol Gautam',
        );
        await tester.enterText(
          find.byKey(const Key('registration_email_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.enterText(
          find.byKey(const Key('registration_phone_input')),
          '9841234567',
        );
        await tester.enterText(
          find.byKey(const Key('registration_password_input')),
          'WakilLegal2026!',
        );
        await tester.tap(find.byKey(const Key('registration_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.registerCalls, 1);
        expect(find.byKey(const Key('otp_title')), findsOneWidget);
        expect(find.textContaining('+9779841234567'), findsOneWidget);

        // Wrong OTP rejected via AuthService.verifyOtp
        for (int i = 0; i < 6; i++) {
          await tester.enterText(find.byKey(Key('otp_box_$i')), '0');
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('otp_verify_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.verifyOtpCalls, 1);
        expect(find.byKey(const Key('otp_error_message')), findsOneWidget);
        expect(
          find.text('Invalid 6-digit OTP verification code.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('otp_title')), findsOneWidget);

        // Valid OTP advances to Citizen workspace
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '742918');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('otp_verify_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.verifyOtpCalls, 2);
        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);

        // Sign out and attempt duplicate registration
        await tester.tap(find.byTooltip('Workspace Menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();

        final toSignup = find.byKey(const Key('to_signup_button'));
        await tester.ensureVisible(toSignup);
        await tester.tap(toSignup);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('registration_name_input')),
          'Bhugol Gautam',
        );
        await tester.enterText(
          find.byKey(const Key('registration_email_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.enterText(
          find.byKey(const Key('registration_phone_input')),
          '9841234567',
        );
        await tester.enterText(
          find.byKey(const Key('registration_password_input')),
          'WakilLegal2026!',
        );
        await tester.tap(find.byKey(const Key('registration_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.registerCalls, 2);
        expect(
          find.byKey(const Key('registration_error_message')),
          findsOneWidget,
        );
        expect(find.textContaining('An account already exists'), findsOneWidget);
        expect(find.byKey(const Key('registration_title')), findsOneWidget);
      },
    );

    testWidgets(
      'OtpVerificationScreen invokes onResendCode when timer reaches 00:00',
      (WidgetTester tester) async {
        int resendCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: OtpVerificationScreen(
              phoneNumber: '+9779841234567',
              onBack: () {},
              onOtpVerified: () {},
              initialTimerSeconds: 0,
              onResendCode: () async {
                resendCalls++;
                return null;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('otp_resend_button')));
        await tester.pumpAndSettle();

        expect(resendCalls, 1);
        expect(
          find.textContaining('A new 6-digit security OTP was sent to +9779841234567.'),
          findsOneWidget,
        );
        expect(find.text('02:00'), findsOneWidget);
      },
    );

    test(
      'AuthService.verifyOtp syncs ManagedUser & SystemConfig to Firestore in live mode and skips in local fallback',
      () async {
        final fakeFirestore = _FakeFirebaseFirestore();
        final fakeUser = _FakeUser(
          uid: 'uid_bhugol_123',
          email: 'bhugol.gautam1@gmail.com',
          phoneNumber: '+9779841234567',
          displayName: 'Bhugol Gautam',
        );
        final fakeAuth = _FakeFirebaseAuth(fakeUser);
        final store = InMemoryKeyValueStore();
        final sessionService = SessionService(store: store);
        await sessionService.setDisclaimerAccepted(true);

        final liveAuthService = AuthService(
          firebaseAuth: fakeAuth,
          firestoreOverride: fakeFirestore,
          sessionService: sessionService,
          roleRoutingService: RoleRoutingService(firestore: fakeFirestore),
        );
        addTearDown(liveAuthService.dispose);

        final result = await liveAuthService.verifyOtp(
          otpCode: '742918',
          verificationId: 'live_verification_id_1',
          phoneNumber: '+9779841234567',
        );

        expect(result.isSuccess, isTrue);
        expect(result.isFallbackMode, isFalse);

        final managedDoc =
            fakeFirestore.store.docs['users/uid_bhugol_123/managed_users/uid_bhugol_123'];
        expect(managedDoc, isNotNull);
        expect(
          managedDoc!.keys.toSet(),
          equals(<String>{
            'userId',
            'fullName',
            'email',
            'phone',
            'accountStatus',
            'joinedLabel',
            'queriesCount',
            'moderationNote',
            'createdAt',
            'updatedAt',
          }),
        );
        expect(managedDoc['userId'], 'uid_bhugol_123');
        expect(managedDoc['accountStatus'], 'ACTIVE');
        expect(managedDoc['queriesCount'], 0);

        final settingsDoc =
            fakeFirestore.store.docs['users/uid_bhugol_123/settings/preferences'];
        expect(settingsDoc, isNotNull);
        expect(
          settingsDoc!.keys.toSet(),
          equals(<String>{
            'userId',
            'systemPrompt',
            'foundationModel',
            'temperature',
            'maxOutputTokens',
            'preferredLanguage',
            'disclaimerAccepted',
            'createdAt',
            'updatedAt',
          }),
        );
        expect(settingsDoc['userId'], 'uid_bhugol_123');
        expect(settingsDoc['preferredLanguage'], 'EN');
        expect(settingsDoc['disclaimerAccepted'], isTrue);

        // Local fallback must never write to Firestore
        final fallbackFirestore = _FakeFirebaseFirestore();
        final fallbackAuth = AuthService(
          firestoreOverride: fallbackFirestore,
          sessionService: SessionService(store: InMemoryKeyValueStore()),
          forceLocalFallback: true,
        );
        addTearDown(fallbackAuth.dispose);
        final fallbackResult = await fallbackAuth.verifyOtp(
          otpCode: '742918',
          verificationId: 'local-otp-1',
          phoneNumber: '+9779841234567',
        );
        expect(fallbackResult.isSuccess, isTrue);
        expect(fallbackResult.isFallbackMode, isTrue);
        expect(fallbackFirestore.store.docs, isEmpty);
      },
    );

    test(
      'AuthService.verifyOtp preserves existing Firestore or local preferredLanguage instead of overwriting with EN',
      () async {
        // Case 1: Existing Firestore settings/preferences doc has 'ne' -> normalized/preserved as 'NP'.
        final fakeFirestore = _FakeFirebaseFirestore();
        const existingUid = 'uid_existing_np';
        fakeFirestore.store.docs['users/$existingUid/settings/preferences'] =
            <String, dynamic>{
          'userId': existingUid,
          'preferredLanguage': 'ne',
          'disclaimerAccepted': false,
        };
        final existingUser = _FakeUser(
          uid: existingUid,
          email: 'existing.np@wakil.np',
          phoneNumber: '+9779841000111',
          displayName: 'Existing NP User',
        );
        final existingSessionService = SessionService(
          store: InMemoryKeyValueStore(),
        );
        await existingSessionService.setDisclaimerAccepted(true);

        final existingAuth = AuthService(
          firebaseAuth: _FakeFirebaseAuth(existingUser),
          firestoreOverride: fakeFirestore,
          sessionService: existingSessionService,
          roleRoutingService: RoleRoutingService(firestore: fakeFirestore),
        );
        addTearDown(existingAuth.dispose);

        final existingRes = await existingAuth.verifyOtp(
          otpCode: '742918',
          verificationId: 'live_ver_existing',
          phoneNumber: '+9779841000111',
        );
        expect(existingRes.isSuccess, isTrue);
        final preservedDoc =
            fakeFirestore.store.docs['users/$existingUid/settings/preferences']!;
        expect(preservedDoc['preferredLanguage'], 'NP');
        expect(preservedDoc['disclaimerAccepted'], isTrue);

        // Case 2: No Firestore doc yet, local store holds 'NP' -> created doc uses 'NP'.
        final localPrefFirestore = _FakeFirebaseFirestore();
        const localUid = 'uid_local_np';
        final localPrefStore = InMemoryKeyValueStore();
        await localPrefStore.write('wakil.prefs.language.$localUid', 'ने');
        final localUser = _FakeUser(
          uid: localUid,
          email: 'local.np@wakil.np',
          phoneNumber: '+9779841000222',
          displayName: 'Local NP User',
        );
        final localSessionService = SessionService(
          store: InMemoryKeyValueStore(),
        );
        await localSessionService.setDisclaimerAccepted(true);

        final localPrefAuth = AuthService(
          firebaseAuth: _FakeFirebaseAuth(localUser),
          firestoreOverride: localPrefFirestore,
          sessionService: localSessionService,
          roleRoutingService: RoleRoutingService(firestore: localPrefFirestore),
          preferencesStore: localPrefStore,
        );
        addTearDown(localPrefAuth.dispose);

        final localRes = await localPrefAuth.verifyOtp(
          otpCode: '742918',
          verificationId: 'live_ver_local',
          phoneNumber: '+9779841000222',
        );
        expect(localRes.isSuccess, isTrue);
        final createdDoc = localPrefFirestore
            .store.docs['users/$localUid/settings/preferences']!;
        expect(createdDoc['preferredLanguage'], 'NP');
      },
    );
  });

  group('Sprint 2 — US-11 OTP Clear Code & Multi-Digit Paste', () {
    testWidgets(
      'Clear Code empties all 6 boxes, disables Verify, clears error text, and focuses otp_box_0',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: OtpVerificationScreen(
              phoneNumber: '+9779841234567',
              onBack: () {},
              onOtpVerified: () {},
              onVerifyOtp: (_) async => 'Invalid 6-digit OTP verification code.',
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (int i = 0; i < 6; i++) {
          await tester.enterText(find.byKey(Key('otp_box_$i')), '${i + 1}');
        }
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('otp_verify_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('otp_error_message')), findsOneWidget);

        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();

        for (int i = 0; i < 6; i++) {
          final field = tester.widget<TextFormField>(
            find.byKey(Key('otp_box_$i')),
          );
          expect(field.controller!.text, isEmpty);
        }
        final verifyBtn = tester.widget<ElevatedButton>(
          find.byKey(const Key('otp_verify_button')),
        );
        expect(verifyBtn.onPressed, isNull);
        expect(find.byKey(const Key('otp_error_message')), findsNothing);

        final box0Editable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('otp_box_0')),
            matching: find.byType(EditableText),
          ),
        );
        expect(box0Editable.focusNode.hasFocus, isTrue);
      },
    );

    testWidgets(
      'Multi-digit paste populates boxes cleanly, strips non-digits, and enables Verify',
      (WidgetTester tester) async {
        String? verifiedCode;
        await tester.pumpWidget(
          MaterialApp(
            home: OtpVerificationScreen(
              phoneNumber: '+9779841234567',
              onBack: () {},
              onOtpVerified: () {},
              onVerifyOtp: (code) async {
                verifiedCode = code;
                return null;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Full 6-digit paste with non-digits stripped
        await tester.enterText(find.byKey(const Key('otp_box_0')), '7a4b2918');
        await tester.pumpAndSettle();

        const expected = ['7', '4', '2', '9', '1', '8'];
        for (int i = 0; i < 6; i++) {
          final field = tester.widget<TextFormField>(
            find.byKey(Key('otp_box_$i')),
          );
          expect(field.controller!.text, expected[i]);
        }

        final verifyBtn = tester.widget<ElevatedButton>(
          find.byKey(const Key('otp_verify_button')),
        );
        expect(verifyBtn.onPressed, isNotNull);

        await tester.tap(find.byKey(const Key('otp_verify_button')));
        await tester.pumpAndSettle();
        expect(verifiedCode, '742918');

        // Partial paste from middle box
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_3')), '918');
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<TextFormField>(find.byKey(const Key('otp_box_3')))
              .controller!
              .text,
          '9',
        );
        expect(
          tester
              .widget<TextFormField>(find.byKey(const Key('otp_box_4')))
              .controller!
              .text,
          '1',
        );
        expect(
          tester
              .widget<TextFormField>(find.byKey(const Key('otp_box_5')))
              .controller!
              .text,
          '8',
        );
      },
    );

    testWidgets(
      'Pre-filled otp_box_0 strips stale digit on 6-digit paste and truncates 8-digit paste on empty box',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: OtpVerificationScreen(
              phoneNumber: '+9779841234567',
              onBack: () {},
              onOtpVerified: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Pre-fill box 0 with '1', then paste '742918' after it -> '1742918'
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1742918');
        await tester.pumpAndSettle();

        const expected = ['7', '4', '2', '9', '1', '8'];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expected[i],
          );
        }

        // Pre-fill box 0 with '1', then paste '742918' before it -> '7429181'
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '7429181');
        await tester.pumpAndSettle();

        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expected[i],
          );
        }

        // Empty box 0 receiving 8 digits truncates to first 6
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '12345678');
        await tester.pumpAndSettle();

        const expectedTruncated = ['1', '2', '3', '4', '5', '6'];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expectedTruncated[i],
          );
        }
      },
    );

    testWidgets(
      'Pre-filled OTP boxes strip stale digit on >=7-digit and 2..5-digit pastes while preserving 6-digit replacement and cursor-0/end pastes',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: OtpVerificationScreen(
              phoneNumber: '+9779841234567',
              onBack: () {},
              onOtpVerified: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // HUNT-2C: Pre-filled otp_box_0 ('1') + 8-digit paste ('74291899') -> '742918'
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '174291899');
        await tester.pumpAndSettle();

        const expectedH2C = ['7', '4', '2', '9', '1', '8'];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expectedH2C[i],
          );
        }

        // HUNT-2E: Pre-filled otp_box_0='1', otp_box_1='2' + 4-digit paste ('3456') in otp_box_1 -> '13456'
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.enterText(find.byKey(const Key('otp_box_1')), '2');
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_1')), '23456');
        await tester.pumpAndSettle();

        const expectedH2E = ['1', '3', '4', '5', '6', ''];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expectedH2E[i],
          );
        }

        // HUNT-2A: Pre-filled otp_box_0 ('1') + direct 6-digit replacement '123456' -> '123456'
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '123456');
        await tester.pumpAndSettle();

        const expectedH2A = ['1', '2', '3', '4', '5', '6'];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expectedH2A[i],
          );
        }

        // HUNT-2B: Pre-filled otp_box_0 ('1') + cursor-0 paste '123451' -> '123451'
        await tester.tap(find.byKey(const Key('otp_clear_button')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('otp_box_0')), '1');
        await tester.pumpAndSettle();
        final editableState = tester.state<EditableTextState>(
          find.descendant(
            of: find.byKey(const Key('otp_box_0')),
            matching: find.byType(EditableText),
          ),
        );
        editableState.userUpdateTextEditingValue(
          const TextEditingValue(
            text: '1234511',
            selection: TextSelection.collapsed(offset: 6),
          ),
          SelectionChangedCause.keyboard,
        );
        await tester.pumpAndSettle();

        const expectedH2B = ['1', '2', '3', '4', '5', '1'];
        for (int i = 0; i < 6; i++) {
          expect(
            tester
                .widget<TextFormField>(find.byKey(Key('otp_box_$i')))
                .controller!
                .text,
            expectedH2B[i],
          );
        }
      },
    );
  });

  group('Sprint 2 — US-12 Recovery Identity Verification & Strength Gauge', () {
    int countFilledGaugeBars(WidgetTester tester) {
      final gaugeRow = tester.widget<Row>(
        find.byKey(const Key('password_strength_gauge')),
      );
      int filled = 0;
      for (final child in gaugeRow.children) {
        final expanded = child as Expanded;
        final container = expanded.child as Container;
        final decoration = container.decoration as BoxDecoration;
        if (decoration.color == AppColors.primaryBlack) {
          filled++;
        }
      }
      return filled;
    }

    testWidgets(
      'Invalid identities show recovery_error_message and valid email/phone advances to Step 2 with 4-bar strength gauge',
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

        for (final badIdentity in <String>['', 'bad-input', '12345']) {
          await tester.enterText(
            find.byKey(const Key('recovery_identity_input')),
            badIdentity,
          );
          await tester.tap(
            find.byKey(const Key('recovery_verify_identity_button')),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('recovery_error_message')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('recovery_new_password_input')),
            findsNothing,
          );
        }

        // Valid Nepali phone accepted
        await tester.enterText(
          find.byKey(const Key('recovery_identity_input')),
          '9841234567',
        );
        await tester.tap(
          find.byKey(const Key('recovery_verify_identity_button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('recovery_new_password_input')),
          findsOneWidget,
        );
        expect(find.text('None'), findsOneWidget);
        expect(countFilledGaugeBars(tester), 0);

        final passwordSteps = <({String pwd, String label, int bars})>[
          (pwd: 'abc', label: 'Weak', bars: 1),
          (pwd: 'abcdefg1', label: 'Fair', bars: 2),
          (pwd: 'Abcdefg1', label: 'Strong', bars: 3),
          (pwd: 'Abcdefg1!', label: 'Very Strong', bars: 4),
        ];
        for (final step in passwordSteps) {
          await tester.enterText(
            find.byKey(const Key('recovery_new_password_input')),
            step.pwd,
          );
          await tester.pumpAndSettle();
          expect(find.text(step.label), findsOneWidget);
          expect(countFilledGaugeBars(tester), step.bars);
        }
      },
    );

    testWidgets(
      'WakilApp surfaces synchronous resetPassword failure on PasswordRecoveryScreen',
      (WidgetTester tester) async {
        final spyAuth = _SpyRegistrationAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
          failPasswordReset: true,
        );
        addTearDown(spyAuth.dispose);

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.passwordRecovery,
            authService: spyAuth,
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

        await tester.enterText(
          find.byKey(const Key('recovery_new_password_input')),
          'StrongPass2026!',
        );
        await tester.tap(find.byKey(const Key('recovery_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.verifyIdentityCalls, 1);
        expect(spyAuth.resetPasswordCalls, 1);
        expect(
          find.byKey(const Key('recovery_error_message')),
          findsOneWidget,
        );
        expect(find.text('Remote password reset rejected.'), findsOneWidget);
        expect(find.byKey(const Key('recovery_title')), findsOneWidget);
      },
    );

    testWidgets(
      'WakilApp synchronous resetPassword updates password, revokes sessions, and allows sign-in only with new password',
      (WidgetTester tester) async {
        final spyAuth = _SpyRegistrationAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(spyAuth.dispose);

        // Seed registered account with old password
        await spyAuth.registerWithDetails(
          fullName: 'Bhugol Gautam',
          email: 'bhugol.gautam1@gmail.com',
          phoneNumber: '9841234567',
          password: 'OldPassword1!',
        );
        await spyAuth.verifyOtp(otpCode: '742918');

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.passwordRecovery,
            authService: spyAuth,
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

        await tester.enterText(
          find.byKey(const Key('recovery_new_password_input')),
          'NewStrongPass99!',
        );
        await tester.tap(find.byKey(const Key('recovery_submit_button')));
        await tester.pumpAndSettle();

        expect(find.text('Welcome to Wakil'), findsOneWidget);
        expect(spyAuth.sessionService.revocationEpoch, 1);
        expect(spyAuth.sessionService.isAuthenticated, isFalse);

        // Old password fails
        await tester.enterText(
          find.byKey(const Key('email_phone_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'OldPassword1!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Incorrect password'), findsOneWidget);

        // New password succeeds
        await tester.enterText(
          find.byKey(const Key('password_input')),
          'NewStrongPass99!',
        );
        await tester.tap(find.byKey(const Key('sign_in_submit_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('citizen_workspace_screen')), findsOneWidget);
      },
    );

    testWidgets(
      'Short complex password Ab1! scores Weak (1) and is rejected by PasswordRecoveryScreen and AuthService.resetPassword',
      (WidgetTester tester) async {
        expect(AuthService.evaluatePasswordStrength('Ab1!'), 1);
        expect(AuthService.evaluatePasswordStrength('abcdefg1'), 2);
        expect(AuthService.evaluatePasswordStrength('Abcdefg1'), 3);
        expect(AuthService.evaluatePasswordStrength('Abcdefg1!'), 4);

        final spyAuth = _SpyRegistrationAuthService(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(spyAuth.dispose);

        final directReset = await spyAuth.resetPassword(
          identity: 'bhugol.gautam1@gmail.com',
          newPassword: 'Ab1!',
        );
        expect(directReset.isSuccess, isFalse);
        expect(directReset.errorCode, 'weak-password');
        spyAuth.resetPasswordCalls = 0;

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.passwordRecovery,
            authService: spyAuth,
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

        await tester.enterText(
          find.byKey(const Key('recovery_new_password_input')),
          'Ab1!',
        );
        await tester.pumpAndSettle();

        expect(find.text('Weak'), findsOneWidget);
        expect(countFilledGaugeBars(tester), 1);

        await tester.tap(find.byKey(const Key('recovery_submit_button')));
        await tester.pumpAndSettle();

        expect(spyAuth.resetPasswordCalls, 0);
        expect(find.byKey(const Key('recovery_error_message')), findsOneWidget);
        expect(
          find.textContaining(
            'Please use at least 8 characters with letters and numbers.',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('recovery_title')), findsOneWidget);
      },
    );

    testWidgets(
      'recovery_identity_input is locked readOnly after Step 1 verification and Step 2 uses verified identity',
      (WidgetTester tester) async {
        String? submittedIdentity;
        await tester.pumpWidget(
          MaterialApp(
            home: PasswordRecoveryScreen(
              onBack: () {},
              onResetSuccess: (_, _, _) {},
              onSubmitReset: (identity, _, _) async {
                submittedIdentity = identity;
                return null;
              },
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

        final identityEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('recovery_identity_input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(identityEditable.readOnly, isTrue);

        // Attempted edit should not change the locked verified identity
        await tester.enterText(
          find.byKey(const Key('recovery_identity_input')),
          'attacker@example.com',
        );
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('recovery_identity_input')),
              )
              .controller!
              .text,
          'bhugol.gautam1@gmail.com',
        );

        await tester.enterText(
          find.byKey(const Key('recovery_new_password_input')),
          'StrongPass2026!',
        );
        await tester.tap(find.byKey(const Key('recovery_submit_button')));
        await tester.pumpAndSettle();

        expect(submittedIdentity, 'bhugol.gautam1@gmail.com');
      },
    );

    testWidgets(
      'Unchecked Remember Device state is preserved after Password Recovery with Global Session Revocation OFF',
      (WidgetTester tester) async {
        final authService = AuthService.localFallback(
          sessionService: SessionService(store: InMemoryKeyValueStore()),
        );
        addTearDown(authService.dispose);

        await tester.pumpWidget(
          WakilApp(
            initialRoute: AppRouteState.login,
            authService: authService,
          ),
        );
        await tester.pumpAndSettle();

        final rememberFinder = find.byKey(const Key('remember_device_checkbox'));
        expect(tester.widget<Checkbox>(rememberFinder).value, isTrue);
        await tester.tap(rememberFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(rememberFinder).value, isFalse);

        await tester.tap(find.byKey(const Key('forgot_password_button')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('recovery_identity_input')),
          'bhugol.gautam1@gmail.com',
        );
        await tester.tap(
          find.byKey(const Key('recovery_verify_identity_button')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('recovery_new_password_input')),
          'NewStrongPass99!',
        );
        await tester.pumpAndSettle();

        final switchFinder = find.byKey(
          const Key('global_session_revocation_switch'),
        );
        expect(tester.widget<Switch>(switchFinder).value, isTrue);
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(switchFinder).value, isFalse);

        await tester.tap(find.byKey(const Key('recovery_submit_button')));
        await tester.pumpAndSettle();

        expect(find.text('Welcome to Wakil'), findsOneWidget);
        expect(tester.widget<Checkbox>(rememberFinder).value, isFalse);
      },
    );
  });
}
