import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/canvas_database_service.dart';
import 'package:wakil_ai/services/prompt_backend_service.dart';
import 'package:wakil_ai/services/prompt_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/services/statute_cache_service.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  testWidgets(
    'US-29/30/34 integration: tapping citation chip in workspace opens sheet and inserts quote into Canvas',
    (WidgetTester tester) async {
      final store = InMemoryKeyValueStore();
      final promptDb = PromptDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'citizen_s5',
      );
      final canvasDb = CanvasDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'citizen_s5',
      );
      final statuteCache = StatuteCacheService(store: store);
      final backend = PromptBackendService(
        databaseService: promptDb,
        userId: 'citizen_s5',
        transport: (query, language, modality, history) async => PromptRagReply(
          answer: 'Landlords must refund deposits promptly under Section 391.',
          citations: const <String>['Muluki Dewani 2074, Sec. 391'],
        ),
      );

      final assistantMsg = await backend.submitPrompt('Security deposit law?');
      expect(assistantMsg, isNotNull);

      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MainWorkspaceScreen(
            userId: 'citizen_s5',
            promptBackendService: backend,
            statuteCacheService: statuteCache,
            canvasDatabaseService: canvasDb,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chipFinder = find.text('Muluki Dewani 2074, Sec. 391');
      await tester.ensureVisible(chipFinder);
      await tester.pumpAndSettle();
      expect(chipFinder, findsOneWidget);

      await tester.tap(chipFinder);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('verbatim_statute_bottom_sheet')), findsOneWidget);
      expect(find.text('Nepal Law Commission'), findsOneWidget);

      await tester.tap(find.byKey(const Key('statute_insert_canvas_button')));
      await tester.pumpAndSettle();

      final docs = await canvasDb.getDocuments(userId: 'citizen_s5');
      expect(docs, hasLength(1));
      expect(docs.first.disputeText, contains('Muluki Dewani 2074, Sec. 391'));

      final updatedMsg = backend.messages.firstWhere((m) => m.id == assistantMsg!.id);
      expect(updatedMsg.hasCanvasDoc, isTrue);
      expect(updatedMsg.canvasDocId, docs.first.id);
    },
  );
}
