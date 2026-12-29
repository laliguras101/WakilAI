import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/app_update_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/widgets/app_update_dialog.dart';

void main() {
  group('AppUpdateService', () {
    test('checks failover candidates, resolves relative URL, and respects dismissal', () async {
      final storage = InMemoryKeyValueStore();
      final requested = <String>[];
      final service = AppUpdateService(
        storage: storage,
        candidatesOverride: () async => <String>[
          'https://offline.example',
          'https://healthy.example',
        ],
        versionOverride: () async => const AppVersionInfo(
          versionName: '1.0.12',
          versionCode: 13,
        ),
        httpGetOverride: (uri, {bool withAuth = false}) async {
          requested.add(uri.host);
          if (uri.host == 'offline.example') return null;
          return <String, dynamic>{
            'available': true,
            'mandatory': false,
            'platform': 'android',
            'version_name': '1.0.13',
            'version_code': 14,
            'release_notes': 'Self-update support added.',
            'sha256': 'a' * 64,
            'size_bytes': 60 * 1024 * 1024,
            'file_name': 'Wakil-v1.0.13-14.apk',
            'download_url': '/api/v1/app/download/Wakil-v1.0.13-14.apk',
            'source': 'backend',
          };
        },
      );

      final info = await service.checkForUpdate(respectDismissed: true);
      expect(requested, <String>['offline.example', 'healthy.example']);
      expect(info, isNotNull);
      expect(
        info!.resolvedDownloadUrl,
        'https://healthy.example/api/v1/app/download/Wakil-v1.0.13-14.apk',
      );
      expect(info.formattedSize, '60.0 MB');

      await service.dismissVersion(14);
      final snoozed = await service.checkForUpdate(respectDismissed: true);
      expect(snoozed, isNull);

      final manual = await service.checkForUpdate(respectDismissed: false);
      expect(manual, isNotNull);
    });

    test('mandatory update ignores dismissal', () async {
      final storage = InMemoryKeyValueStore();
      await storage.write(AppUpdateService.dismissedVersionKey, '99');
      final service = AppUpdateService(
        storage: storage,
        candidatesOverride: () async => <String>['https://healthy.example'],
        versionOverride: () async => const AppVersionInfo(
          versionName: '1.0.12',
          versionCode: 13,
        ),
        httpGetOverride: (uri, {bool withAuth = false}) async => <String, dynamic>{
          'available': true,
          'mandatory': true,
          'version_name': '1.0.20',
          'version_code': 21,
          'download_url': '/api/v1/app/download/Wakil-v1.0.20-21.apk',
        },
      );
      final info = await service.checkForUpdate(respectDismissed: true);
      expect(info, isNotNull);
      expect(info!.mandatory, isTrue);
    });
  });

  group('showAppUpdateDialog', () {
    testWidgets('handles download progress and unknown-sources permission flow at 360x800', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var installedCached = false;
      final service = AppUpdateService(
        storage: InMemoryKeyValueStore(),
        downloadOverride: (info, onProgress) async {
          onProgress?.call(
            const AppUpdateProgress(receivedBytes: 30 * 1024 * 1024, totalBytes: 60 * 1024 * 1024),
          );
          return const AppUpdateInstallResult(
            status: AppUpdateInstallStatus.permissionRequired,
            fileName: 'Wakil-v1.0.13-14.apk',
          );
        },
        installCachedOverride: (fileName, sha256) async {
          installedCached = true;
          return const AppUpdateInstallResult(
            status: AppUpdateInstallStatus.installing,
            fileName: 'Wakil-v1.0.13-14.apk',
          );
        },
      );

      const info = AppUpdateInfo(
        available: true,
        mandatory: false,
        platform: 'android',
        versionName: '1.0.13',
        versionCode: 14,
        releaseNotes: 'Backend-driven updates with SHA-256 verification.',
        sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        sizeBytes: 60 * 1024 * 1024,
        fileName: 'Wakil-v1.0.13-14.apk',
        downloadUrl: 'https://healthy.example/api/v1/app/download/Wakil-v1.0.13-14.apk',
        source: 'backend',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showAppUpdateDialog(ctx, info, service: service),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('app_update_dialog')), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.textContaining('60.0 MB'), findsOneWidget);

      await tester.tap(find.byKey(const Key('app_update_confirm_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('app_update_install_now_button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('app_update_install_now_button')));
      await tester.pumpAndSettle();

      expect(installedCached, isTrue);
      expect(find.textContaining('Opening Android installer'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hides Later button for mandatory update', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showAppUpdateDialog(
                  ctx,
                  const AppUpdateInfo(
                    available: true,
                    mandatory: true,
                    platform: 'android',
                    versionName: '1.0.14',
                    versionCode: 15,
                    downloadUrl: 'https://healthy.example/api/v1/app/download/Wakil.apk',
                  ),
                  service: AppUpdateService(storage: InMemoryKeyValueStore()),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('app_update_later_button')), findsNothing);
      expect(find.text('Required update'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
