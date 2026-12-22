import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/chat_history_service.dart';
import 'package:wakil_ai/services/session_service.dart';

void main() {
  test(
    'chat waits for a slow grounded backend reply instead of timing out at the sync timeout',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        await Future<void>.delayed(const Duration(milliseconds: 600));
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, dynamic>{
            'answer': 'Muluki Civil Code 2074 governs theft punishment.',
            'language': 'EN',
            'citations': <Map<String, String>>[
              <String, String>{
                'citation_label': 'Muluki Civil Code 2074, Sec. 243',
              },
            ],
          }),
        );
        await request.response.close();
      });

      final service = ChatHistoryService(
        localStore: InMemoryKeyValueStore(),
        backendBaseUrl: 'http://127.0.0.1:${server.port}',
        operationTimeout: const Duration(milliseconds: 100),
      );

      final result = await service.appendTurn(
        'uid_slow_backend',
        '',
        'What is the punishment for theft?',
        language: 'EN',
      );

      expect(result.assistantMessage.content, contains('Muluki Civil Code'));
      expect(
        result.assistantMessage.citations,
        contains('Muluki Civil Code 2074, Sec. 243'),
      );
    },
  );
}
