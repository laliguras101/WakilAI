import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/canvas_document.dart';
import 'package:wakil_ai/services/canvas_document_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/view/canvas/widgets/canvas_header_bar.dart';
import 'package:wakil_ai/view/canvas/widgets/canvas_inline_preview_shell.dart';

CanvasDocumentRecord _sampleDoc({String body = 'Clause 1: Rent Agreement'}) {
  return CanvasDocumentRecord.create(
    docId: 'doc_rent_001',
    userId: 'user_test_1',
    title: 'House Rent Agreement',
    nepaliTitle: 'घरभाडा सम्झौता',
    statuteBadge: 'Muluki Civil Code 2074, Sec. 386',
    landlordName: 'Ram Bahadur',
    tenantName: 'Sita Sharma',
    propertyAddress: 'Lalitpur-3',
    monthlyRentNpr: 35000,
    securityDepositNpr: 70000,
    durationText: '12 months',
    utilitiesText: 'Tenant pays electricity and water',
    disputeText: 'District Court Lalitpur',
    body: body,
    now: DateTime.utc(2026, 12, 21, 5, 0),
  );
}

void main() {
  group('US-37 Domain Models & Revision History', () {
    test('toFirestoreMap emits strict 14-field LegalDocument contract', () {
      final map = _sampleDoc().toFirestoreMap();
      expect(map.keys.toSet(), <String>{
        'userId',
        'title',
        'nepaliTitle',
        'statuteBadge',
        'landlordName',
        'tenantName',
        'propertyAddress',
        'monthlyRentNpr',
        'securityDepositNpr',
        'durationText',
        'utilitiesText',
        'disputeText',
        'createdAt',
        'updatedAt',
      });
      expect(map['title'], 'House Rent Agreement');
      expect(map['monthlyRentNpr'], 35000);
    });

    test('CanvasRevisionHistory supports undo, redo, and truncates forward stack on new edit', () {
      final initial = CanvasDocumentSnapshot(
        version: 1,
        title: 'Draft',
        content: 'v1',
        savedAt: DateTime.utc(2026, 12, 20),
      );
      var history = CanvasRevisionHistory.seeded(initial);
      expect(history.canUndo, isFalse);
      expect(history.canRedo, isFalse);

      history = history.pushRevision(title: 'Draft', content: 'v2');
      history = history.pushRevision(title: 'Draft', content: 'v3');
      expect(history.currentVersion, 3);
      expect(history.canUndo, isTrue);

      history = history.undo();
      expect(history.current.content, 'v2');
      expect(history.canRedo, isTrue);

      history = history.redo();
      expect(history.current.content, 'v3');

      history = history.undo();
      history = history.pushRevision(title: 'Draft', content: 'v3-branch');
      expect(history.canRedo, isFalse);
      expect(history.current.content, 'v3-branch');
    });

    test('JSON round-trip preserves header state and revision history', () {
      final original = _sampleDoc().copyWith(
        viewMode: CanvasViewMode.preview,
        saveStatus: CanvasSaveStatus.offline,
        isFullscreen: true,
      );
      final restored = CanvasDocumentRecord.fromJson(original.toJson());
      expect(restored.docId, original.docId);
      expect(restored.viewMode, CanvasViewMode.preview);
      expect(restored.saveStatus, CanvasSaveStatus.offline);
      expect(restored.isFullscreen, isTrue);
      expect(restored.version, original.version);
    });
  });

  group('US-37 CanvasDocumentService Persistence', () {
    test('saves revisions, steps undo/redo, and logs audit events offline', () async {
      final store = InMemoryKeyValueStore();
      final service = CanvasDocumentService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'user_test_1',
      );

      final v1 = await service.saveDocument(_sampleDoc());
      final v2 = await service.pushRevision(
        v1,
        title: 'House Rent Agreement (Revised)',
        content: 'Clause 1: Revised rent terms',
        summary: 'Edited clause 1',
      );
      expect(v2.version, 2);
      expect(v2.saveStatus, CanvasSaveStatus.saved);

      final loaded = await service.loadDocument(v2.docId);
      expect(loaded, isNotNull);
      expect(loaded!.title, 'House Rent Agreement (Revised)');

      final undone = await service.undo(v2);
      expect(undone.version, 1);
      expect(undone.body, 'Clause 1: Rent Agreement');

      final redone = await service.redo(undone);
      expect(redone.version, 2);
      expect(redone.body, 'Clause 1: Revised rent terms');

      final events = await service.listHeaderActions();
      expect(events.map((e) => e.action).toList(), <CanvasHeaderAction>[
        CanvasHeaderAction.redo,
        CanvasHeaderAction.undo,
      ]);
    });
  });

  group('US-37 CanvasHeaderBar & InlinePreviewShell Widgets', () {
    testWidgets('renders all wide-mode Gemini inline-preview controls and fires callbacks', (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var undoCount = 0;
      var redoCount = 0;
      var exportCount = 0;
      var shareCount = 0;
      var fullscreenCount = 0;
      var closeCount = 0;
      CanvasViewMode? selectedMode;
      String? renamedTitle;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CanvasHeaderBar(
              title: 'Rent Agreement',
              version: 3,
              saveStatus: CanvasSaveStatus.saved,
              viewMode: CanvasViewMode.edit,
              canUndo: true,
              canRedo: true,
              onTitleSubmitted: (value) => renamedTitle = value,
              onUndo: () => undoCount++,
              onRedo: () => redoCount++,
              onViewModeChanged: (mode) => selectedMode = mode,
              onExport: () => exportCount++,
              onShare: () => shareCount++,
              onToggleFullscreen: () => fullscreenCount++,
              onClose: () => closeCount++,
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('canvas_header_title_text')), findsOneWidget);
      expect(find.byKey(const Key('canvas_header_cloud_done_icon')), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('v3'), findsOneWidget);

      await tester.tap(find.byKey(const Key('canvas_header_undo_button')));
      await tester.tap(find.byKey(const Key('canvas_header_redo_button')));
      await tester.tap(find.byKey(const Key('canvas_header_mode_preview')));
      await tester.tap(find.byKey(const Key('canvas_header_export_button')));
      await tester.tap(find.byKey(const Key('canvas_header_share_button')));
      await tester.tap(find.byKey(const Key('canvas_header_fullscreen_button')));
      await tester.tap(find.byKey(const Key('canvas_header_close_button')));
      await tester.pump();

      expect(undoCount, 1);
      expect(redoCount, 1);
      expect(selectedMode, CanvasViewMode.preview);
      expect(exportCount, 1);
      expect(shareCount, 1);
      expect(fullscreenCount, 1);
      expect(closeCount, 1);

      // Inline title rename
      await tester.tap(find.byKey(const Key('canvas_header_title_button')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('canvas_header_title_input')),
        'Updated Lease Deed',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(renamedTitle, 'Updated Lease Deed');
    });

    testWidgets('compact 360dp phone layout collapses secondary controls without overflow', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var exportCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CanvasHeaderBar(
              title: 'Very Long Nepali Legal Agreement Draft Title',
              saveStatus: CanvasSaveStatus.saved,
              isNepali: true,
              canUndo: false,
              canRedo: false,
              onExport: () => exportCount++,
              onClose: () {},
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('सेभ भयो'), findsOneWidget);
      expect(find.byKey(const Key('canvas_header_overflow_menu')), findsOneWidget);

      await tester.tap(find.byKey(const Key('canvas_header_overflow_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('निर्यात गर्नुहोस्'));
      await tester.pumpAndSettle();
      expect(exportCount, 1);
    });

    testWidgets('CanvasInlinePreviewShell handles edit -> autosave -> undo -> redo -> preview', (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final service = CanvasDocumentService(
        store: InMemoryKeyValueStore(),
        firestoreProvider: () => null,
        defaultUserId: 'user_test_1',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CanvasInlinePreviewShell(
              initialDocument: _sampleDoc(body: 'Initial clause'),
              service: service,
              autosaveDebounce: const Duration(milliseconds: 50),
            ),
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const Key('canvas_inline_editor_field')),
        'Initial clause + updated terms',
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      expect(find.text('v2'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);

      await tester.tap(find.byKey(const Key('canvas_header_undo_button')));
      await tester.pumpAndSettle();
      expect(find.text('v1'), findsOneWidget);

      await tester.tap(find.byKey(const Key('canvas_header_redo_button')));
      await tester.pumpAndSettle();
      expect(find.text('v2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('canvas_header_mode_preview')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('canvas_inline_preview_pane')), findsOneWidget);
      expect(find.text('Initial clause + updated terms'), findsOneWidget);
    });
  });
}
