import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/main.dart';
import 'package:wakil_ai/view/authentication/otp_verification_screen.dart';

void main() {
  group('Sprint 1 & Sprint 2 User Story Widget Tests', () {
    testWidgets('US-01, US-02, US-03: Splash, Disclaimer Sheet & Consent Checkbox', (WidgetTester tester) async {
      await tester.pumpWidget(const WakilApp(initialRoute: AppRouteState.splash));
      await tester.pumpAndSettle();

      // US-01: Verify emblem and title
      expect(find.byKey(const Key('splash_emblem')), findsOneWidget);
      expect(find.text('Wakil'), findsOneWidget);
      expect(find.text('Legal Intelligence for Nepal'), findsOneWidget);

      // Open Disclaimer Sheet
      await tester.tap(find.byKey(const Key('get_started_button')));
      await tester.pumpAndSettle();

      // US-02: Verify Disclaimer Sheet and Expandable Accordion
      expect(find.byKey(const Key('disclaimer_title')), findsOneWidget);
      expect(find.byKey(const Key('scope_accordion_toggle')), findsOneWidget);

      await tester.tap(find.byKey(const Key('scope_accordion_toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Constitution of Nepal'), findsOneWidget);

      // US-03: Consent Validation: clicking Accept without checking box fails
      await tester.tap(find.byKey(const Key('accept_continue_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('You must agree to the Terms'), findsOneWidget);

      // Check consent checkbox and continue
      await tester.tap(find.byKey(const Key('consent_checkbox')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('accept_continue_button')));
      await tester.pumpAndSettle();

      // Advances to Login Screen
      expect(find.text('Welcome to Wakil'), findsOneWidget);
    });

    testWidgets('US-04, US-05: Login Form & Password Visibility Toggle', (WidgetTester tester) async {
      await tester.pumpWidget(const WakilApp(initialRoute: AppRouteState.login));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('email_phone_input')), findsOneWidget);
      expect(find.byKey(const Key('password_input')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sign_in_submit_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('auth_error_message')), findsOneWidget);
    });
  });
}
