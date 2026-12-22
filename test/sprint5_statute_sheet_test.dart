import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/view/chat/widgets/statute_bottom_sheet.dart';

void main() {
  final sampleStatute = NepalStatuteCatalog.lookup('Muluki Dewani 2074, Sec. 391');

  Widget buildHost({
    StatuteReference? statute,
    Future<void> Function(StatuteReference, StatuteLanguageTab)? onInsert,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showStatuteBottomSheet(
              context: context,
              statute: statute ?? sampleStatute,
              onInsertToCanvas: onInsert,
            ),
            child: const Text('Open Sheet'),
          ),
        ),
      ),
    );
  }

  testWidgets('US-30, US-31, US-32: displays provenance, switches tabs, shows precedent', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildHost());
    await tester.tap(find.text('Open Sheet'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('verbatim_statute_bottom_sheet')), findsOneWidget);
    expect(find.text('Nepal Law Commission'), findsOneWidget);
    expect(find.text('Act No. 32 of 2074 BS'), findsOneWidget);
    expect(find.text('391'), findsOneWidget);
    expect(find.textContaining('Refund of Security Deposit'), findsOneWidget);
    expect(find.byKey(const Key('statute_precedent_note_box')), findsOneWidget);
    expect(find.text('Division Bench'), findsOneWidget);

    await tester.tap(find.byKey(const Key('statute_tab_nepali')));
    await tester.pumpAndSettle();
    expect(find.textContaining('दफा ३९१'), findsOneWidget);
  });

  testWidgets('US-34: invokes Insert Quote into Drafting Canvas callback', (
    WidgetTester tester,
  ) async {
    StatuteLanguageTab? insertedTab;
    StatuteReference? insertedStatute;
    await tester.pumpWidget(
      buildHost(
        onInsert: (statute, tab) async {
          insertedStatute = statute;
          insertedTab = tab;
        },
      ),
    );
    await tester.tap(find.text('Open Sheet'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('statute_tab_nepali')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('statute_insert_canvas_button')));
    await tester.pumpAndSettle();

    expect(insertedStatute?.id, sampleStatute.id);
    expect(insertedTab, StatuteLanguageTab.nepali);
    expect(find.byKey(const Key('statute_inline_toast')), findsOneWidget);
  });

  testWidgets('US-35: dismisses cleanly via Close (X) button', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildHost());
    await tester.tap(find.text('Open Sheet'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('statute_sheet_close_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('verbatim_statute_bottom_sheet')), findsNothing);
  });

  testWidgets('US-35: dismisses cleanly via backdrop scrim tap', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildHost());
    await tester.tap(find.text('Open Sheet'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('verbatim_statute_bottom_sheet')), findsOneWidget);
    await tester.tapAt(const Offset(16, 16));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('verbatim_statute_bottom_sheet')), findsNothing);
  });
}
