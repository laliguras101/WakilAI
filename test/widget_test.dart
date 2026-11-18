import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/main.dart';

void main() {
  group('Sprint 1 & Sprint 2 User Story Widget Tests', () {
    testWidgets('US-01, US-02: Splash & Mandatory Legal Disclaimer Sheet', (WidgetTester tester) async {
      await tester.pumpWidget(const WakilApp(initialRoute: AppRouteState.splash));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('splash_emblem')), findsOneWidget);
      await tester.tap(find.byKey(const Key('get_started_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('disclaimer_title')), findsOneWidget);
      await tester.tap(find.byKey(const Key('scope_accordion_toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Constitution of Nepal'), findsOneWidget);
    });
  });
}
