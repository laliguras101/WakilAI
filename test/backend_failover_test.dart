import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/backend_discovery.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    BackendDiscovery.resetForTest();
  });

  test('priority order places homelab first, then desktop-3ep8fpk, then registry teammates', () {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>[
        'https://teammate-a.tailnet.ts.net/',
        'http://insecure-public.example.com',
      ],
    );
    final list = BackendDiscovery.candidates();
    expect(list.first, 'https://homelab.taild48847.ts.net');
    expect(list[1], 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(list, contains('https://teammate-a.tailnet.ts.net'));
    expect(list, isNot(contains('http://insecure-public.example.com')));
  });

  test('failoverFrom skips dead primary and falls back to PC then teammate node', () async {
    BackendDiscovery.resetForTest(
      registryUrls: const <String>['https://teammate-a.tailnet.ts.net'],
    );
    final healthy = <String>{
      'https://desktop-3ep8fpk.taila38ac5.ts.net',
      'https://teammate-a.tailnet.ts.net',
    };
    BackendDiscovery.healthProbeOverride = (url, _) async => healthy.contains(url);

    // Primary fails -> should automatically pick desktop-3ep8fpk.
    final second = await BackendDiscovery.failoverFrom(
      'https://homelab.taild48847.ts.net',
      scanLocalNetwork: false,
    );
    expect(second, 'https://desktop-3ep8fpk.taila38ac5.ts.net');
    expect(
      PromptBackendService.defaultBackendBaseUrl(),
      'https://desktop-3ep8fpk.taila38ac5.ts.net',
    );
    expect(BackendDiscovery.isCoolingDown('https://homelab.taild48847.ts.net'), isTrue);

    // Secondary also fails -> should automatically jump to teammate node.
    final third = await BackendDiscovery.failoverFrom(
      second!,
      exclude: const <String>{'https://homelab.taild48847.ts.net'},
      scanLocalNetwork: false,
    );
    expect(third, 'https://teammate-a.tailnet.ts.net');
    expect(
      PromptBackendService.defaultBackendBaseUrl(),
      'https://teammate-a.tailnet.ts.net',
    );
  });

  test('isFailoverWorthyError detects 429/502/503/504 and network errors', () {
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 502 Bad Gateway')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 503 Unavailable')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 429 Quota')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const SocketException('refused')), isTrue);
    expect(BackendDiscovery.isFailoverWorthyError(const HttpException('HTTP 400 Invalid request')), isFalse);
  });
}
