import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/canvas_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/services/statute_cache_service.dart';
import 'package:wakil_ai/view/chat/widgets/grounding_citation_chips.dart';
import 'package:wakil_ai/view/chat/widgets/statute_bottom_sheet.dart';

void main() {
  testWidgets(
    'US-29/30/34 integration: tapping citation chip opens StatuteBottomSheet and inserts quote into CanvasDatabaseService',
    (WidgetTester tester) async {
      final store = InMemoryKeyValueStore();
      final canvasDb = CanvasDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'citizen_s5',
      );
      final statuteCache = StatuteCacheService(store: store);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => GroundingCitationChips(
                messageId: 'msg_s5',
                citations: const <String>['Muluki Dewani 2074, Sec. 391'],
                onTapCitation: (rawCitation) async {
                  final statute = await statuteCache.resolve(rawCitation);
                  if (!context.mounted) return;
                  await showStatuteBottomSheet(
                    context: context,
                    statute: statute,
                    onInsertToCanvas: (selected, tab) async {
                      await canvasDb.insertCitationQuote(
                        selected,
                        languageTab: tab,
                        userId: 'citizen_s5',
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );

      final chipFinder = find.text('Muluki Dewani 2074, Sec. 391');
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
    },
  );
}
