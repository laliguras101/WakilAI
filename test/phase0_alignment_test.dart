import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/main.dart';
import 'package:wakil_ai/services/session_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const mobileViewport = Size(390, 844);
  const testViewport = Size(800, 600);
  const viewports = <({String label, Size size})>[
    (label: '390x844 mobile', size: mobileViewport),
    (label: '800x600 test', size: testViewport),
  ];

  void configureViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<void> pumpAndVerifyNoOverflow(
    WidgetTester tester,
    Widget widget,
  ) async {
    await tester.pumpWidget(widget);
    await tester.pumpAndSettle();
  }

  group('Phase 0 — Theme & Swiss Light Monochrome Design System', () {
    test('AppColors exposes exact Swiss / Gemini Light Monochrome tokens', () {
      // Surface hierarchy
      expect(AppColors.surfacePure.toARGB32(), 0xFFFFFFFF);
      expect(AppColors.surfaceCanvas.toARGB32(), 0xFFF9F9FA);
      expect(AppColors.surfaceLow.toARGB32(), 0xFFF3F3F4);
      expect(AppColors.surfaceContainer.toARGB32(), 0xFFEEEEEF);
      expect(AppColors.surfaceHigh.toARGB32(), 0xFFE8E8E9);
      expect(AppColors.surfaceHighest.toARGB32(), 0xFFE2E2E3);

      // Ink, typography & outlines
      expect(AppColors.primaryBlack.toARGB32(), 0xFF000000);
      expect(AppColors.textPrimary.toARGB32(), 0xFF1A1C1D);
      expect(AppColors.textOnVariant.toARGB32(), 0xFF47464B);
      expect(AppColors.textSecondary.toARGB32(), 0xFF5D5E66);
      expect(AppColors.textMuted.toARGB32(), 0xFF77767B);
      expect(AppColors.outlineVariant.toARGB32(), 0xFFC8C5CB);

      // Error hierarchy
      expect(AppColors.crimsonError.toARGB32(), 0xFFBA1A1A);
      expect(AppColors.onErrorContainer.toARGB32(), 0xFF93000A);
      expect(AppColors.errorContainer.toARGB32(), 0xFFFFDAD6);

      // Google 4-color brand mark tokens
      expect(AppColors.googleBlue.toARGB32(), 0xFF4285F4);
      expect(AppColors.googleGreen.toARGB32(), 0xFF34A853);
      expect(AppColors.googleYellow.toARGB32(), 0xFFFBBC05);
      expect(AppColors.googleRed.toARGB32(), 0xFFEA4335);

      // Semantic aliases
      expect(AppColors.surfaceCard, AppColors.surfacePure);
      expect(AppColors.surfaceBackground, AppColors.surfaceCanvas);
      expect(AppColors.borderSubtle, AppColors.surfaceHighest);
      expect(AppColors.crimsonRed, AppColors.crimsonError);
    });

    testWidgets('WakilApp configures Material 3 Light Monochrome ThemeData', (
      WidgetTester tester,
    ) async {
      final authService = AuthService.localFallback();
      addTearDown(() async => authService.dispose());

      await pumpAndVerifyNoOverflow(
        tester,
        WakilApp(
          initialRoute: AppRouteState.splash,
          authService: authService,
        ),
      );

      final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      final theme = materialApp.theme!;
      final scheme = theme.colorScheme;

      expect(materialApp.debugShowCheckedModeBanner, isFalse);
      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.light);
      expect(theme.scaffoldBackgroundColor.toARGB32(), 0xFFFFFFFF);
      expect(theme.primaryColor.toARGB32(), 0xFF000000);

      expect(scheme.brightness, Brightness.light);
      expect(scheme.primary.toARGB32(), 0xFF000000);
      expect(scheme.onPrimary.toARGB32(), 0xFFFFFFFF);
      expect(scheme.secondary.toARGB32(), 0xFF5D5E66);
      expect(scheme.surface.toARGB32(), 0xFFFFFFFF);
      expect(scheme.onSurface.toARGB32(), 0xFF1A1C1D);
      expect(scheme.surfaceContainerLowest.toARGB32(), 0xFFFFFFFF);
      expect(scheme.surfaceContainerLow.toARGB32(), 0xFFF3F3F4);
      expect(scheme.surfaceContainer.toARGB32(), 0xFFEEEEEF);
      expect(scheme.surfaceContainerHigh.toARGB32(), 0xFFE8E8E9);
      expect(scheme.surfaceContainerHighest.toARGB32(), 0xFFE2E2E3);
      expect(scheme.onSurfaceVariant.toARGB32(), 0xFF47464B);
      expect(scheme.outline.toARGB32(), 0xFF77767B);
      expect(scheme.outlineVariant.toARGB32(), 0xFFC8C5CB);
      expect(scheme.error.toARGB32(), 0xFFBA1A1A);
      expect(scheme.errorContainer.toARGB32(), 0xFFFFDAD6);
      expect(scheme.onErrorContainer.toARGB32(), 0xFF93000A);

      expect(theme.appBarTheme.backgroundColor?.toARGB32(), 0xFFFFFFFF);
      expect(theme.appBarTheme.foregroundColor?.toARGB32(), 0xFF1A1C1D);
      expect(theme.appBarTheme.elevation, 0);
      expect(theme.bottomSheetTheme.backgroundColor?.toARGB32(), 0xFFFFFFFF);
    });
  });
  group('Phase 0 — SessionService', () {
    test(
      'ResilientSecureStorage falls back cleanly when platform channel fails',
      () async {
        final failingStorage = _ThrowingSecureStorage();
        final resilientStore = ResilientSecureStorage(storage: failingStorage);
        final service = SessionService(store: resilientStore);
        addTearDown(service.dispose);

        expect(service.isUsingMemoryFallback, isFalse);

        final saved = await service.saveSession(
          userId: 'uid_fallback',
          identifier: 'fallback@wakil.ai',
          role: WakilUserRole.citizen,
          rememberDevice: true,
        );

        expect(service.isUsingMemoryFallback, isTrue);
        expect(saved.identifier, 'fallback@wakil.ai');

        final restored = await service.restoreRememberedSession();
        expect(restored, isNotNull);
        expect(restored!.userId, 'uid_fallback');
      },
    );
  });
}

class _ThrowingSecureStorage extends FlutterSecureStorage {
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    throw MissingPluginException('No platform channel in headless test');
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    throw MissingPluginException('No platform channel in headless test');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    throw MissingPluginException('No platform channel in headless test');
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    throw MissingPluginException('No platform channel in headless test');
  }
}
