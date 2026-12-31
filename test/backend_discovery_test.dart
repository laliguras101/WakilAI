import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/backend_discovery.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';

void main() {
  group('BackendDiscovery', () {
    test('always includes loopback and emulator aliases in candidates', () {
      final urls = BackendDiscovery.candidates();
      expect(urls, contains('http://127.0.0.1:8000'));
      expect(urls, contains('http://127.0.0.1:8001'));
      expect(urls, contains('http://10.0.2.2:8000'));
      expect(urls, contains('http://10.0.2.2:8001'));
    });

    test('puts the saved URL after the equal-priority default pool without duplicates', () {
      final urls = BackendDiscovery.candidates(
        saved: 'http://192.168.1.50:8000/',
      );
      expect(urls, contains('http://192.168.1.50:8000'));
      expect(urls.indexOf('http://192.168.1.50:8000'), greaterThanOrEqualTo(BackendDiscovery.defaultFailoverPool.length));
      expect(urls.indexOf('http://192.168.1.50:8000'), lessThan(urls.indexOf('http://127.0.0.1:8000')));
      expect(urls.where((u) => u == 'http://192.168.1.50:8000').length, 1);
    });

    test('scans the /24 subnet of private LAN IPs', () {
      final urls = BackendDiscovery.candidates(
        localIps: const <String>['192.168.2.219'],
      );
      expect(urls, contains('http://192.168.2.1:8000'));
      expect(urls, contains('http://192.168.2.254:8000'));
      expect(urls, contains('http://192.168.2.219:8000'));
      expect(urls.any((u) => u.contains('192.169.')), isFalse);
    });

    test('does not scan public IP ranges', () {
      final urls = BackendDiscovery.candidates(
        localIps: const <String>['8.8.8.8'],
      );
      expect(urls.any((u) => u.contains('8.8.8.')), isFalse);
    });

    test('platform fallback stays 127.0.0.1 on non-Android test VM', () {
      expect(BackendDiscovery.platformFallback, 'http://127.0.0.1:8000');
    });

    test('defaultBackendBaseUrl resolves to default failover pool in tests', () {
      expect(
        PromptBackendService.defaultBackendBaseUrl(),
        BackendDiscovery.defaultFailoverPool.first,
      );
    });
  });
}
