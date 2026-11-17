import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/main.dart';

void main() {
  group('Sprint 1 & Sprint 2 User Story Widget Tests', () {
    testWidgets('US-01: Splash Screen Emblem & Branding', (WidgetTester tester) async {
      await tester.pumpWidget(const WakilApp(initialRoute: AppRouteState.splash));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('splash_emblem')), findsOneWidget);
      expect(find.text('Wakil'), findsOneWidget);
      expect(find.text('Legal Intelligence for Nepal'), findsOneWidget);
    });
  });
}
