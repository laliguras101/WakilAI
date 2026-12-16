import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/constants/app_colors.dart';
import 'package:wakil_ai/services/services.dart';
import 'package:wakil_ai/view/chat/widgets/grounding_citation_chip.dart';
import 'package:wakil_ai/view/dashboard/main_workspace_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewports = <({String label, Size size})>[
    (label: '390x844 mobile', size: Size(390, 844)),
    (label: '800x600 tablet', size: Size(800, 600)),
  ];

  void configureViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<void> scrollToAndExpectVisible(
    WidgetTester tester,
    Finder finder,
  ) async {
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Container findChipSurfaceContainer(WidgetTester tester, Key chipKey) {
    final containers = tester
        .widgetList<Container>(
          find.descendant(
            of: find.byKey(chipKey),
            matching: find.byType(Container),
          ),
        )
        .where((c) => c.decoration is BoxDecoration)
        .toList();
    expect(containers, isNotEmpty);
    return containers.first;
  }

  group('US-29 Widget — GroundingCitationChipWidget Figma 29:267 Tokens', () {
    testWidgets(
      'renders monospace typography, Figma surfaceHigh/surfaceContainer colors, distinct source icons, trailing arrow, and verified/EN-NP tooltip states',
      (WidgetTester tester) async {
        configureViewport(tester, const Size(390, 844));

        const statuteChip = GroundingCitationChip(
          id: 'chip_statute',
          label: 'Muluki Dewani 2074, Sec. 391',
          displayBadge: 'Muluki Dewani 2074, Sec. 391',
          sourceType: GroundingSourceType.statute,
          actName: 'Muluki Dewani 2074',
          sectionNum: '391',
        );
        const nkpChip = GroundingCitationChip(
          id: 'chip_nkp',
          label: 'NKP 2078 Decision #10245',
          displayBadge: 'NKP 2078 Decision #10245',
          sourceType: GroundingSourceType.nkpPrecedent,
          actName: 'NKP 2078',
          decisionNumber: '10245',
          verified: true,
        );
        const regChip = GroundingCitationChip(
          id: 'chip_reg',
          label: 'Tenancy Rules 2075',
          displayBadge: 'Tenancy Rules 2075',
          sourceType: GroundingSourceType.regulation,
        );
        const webChip = GroundingCitationChip(
          id: 'chip_web',
          label: 'Supreme Court Portal',
          displayBadge: 'Web: supremecourt.gov.np',
          sourceType: GroundingSourceType.web,
          url: 'https://supremecourt.gov.np',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    GroundingCitationChipWidget(
                      key: const Key('chip_statute'),
                      chip: statuteChip,
                      onTap: () {},
                    ),
                    GroundingCitationChipWidget(
                      key: const Key('chip_nkp'),
                      chip: nkpChip,
                      isNepali: true,
                      onTap: () {},
                    ),
                    GroundingCitationChipWidget(
                      key: const Key('chip_reg'),
                      chip: regChip,
                      isSelected: true,
                      onTap: () {},
                    ),
                    GroundingCitationChipWidget(
                      key: const Key('chip_web'),
                      chip: webChip,
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Surface token checks (#E8E8E9 surfaceHigh for statute vs #EEEEEF surfaceContainer)
        final statuteBox =
            findChipSurfaceContainer(tester, const Key('chip_statute'))
                    .decoration
                as BoxDecoration;
        expect(statuteBox.color, AppColors.surfaceHigh);

        final nkpBox =
            findChipSurfaceContainer(tester, const Key('chip_nkp')).decoration
                as BoxDecoration;
        expect(nkpBox.color, AppColors.surfaceContainer);
        expect((nkpBox.border! as Border).top.color, AppColors.primaryBlack);

        final regBox =
            findChipSurfaceContainer(tester, const Key('chip_reg')).decoration
                as BoxDecoration;
        expect(regBox.color, AppColors.surfaceContainer);
        expect((regBox.border! as Border).top.color, AppColors.primaryBlack);

        final webBox =
            findChipSurfaceContainer(tester, const Key('chip_web')).decoration
                as BoxDecoration;
        expect(webBox.color, AppColors.surfaceContainer);

        // Distinct icons + trailing north_east arrow + verified badge
        expect(
          find.descendant(
            of: find.byKey(const Key('chip_statute')),
            matching: find.byIcon(Icons.gavel_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('chip_nkp')),
            matching: find.byIcon(Icons.account_balance_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('chip_nkp')),
            matching: find.byIcon(Icons.verified_rounded),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('chip_reg')),
            matching: find.byIcon(Icons.description_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('chip_web')),
            matching: find.byIcon(Icons.public_outlined),
          ),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.north_east), findsNWidgets(4));

        // Monospace typography verification across all chips
        for (final key in const <Key>[
          Key('chip_statute'),
          Key('chip_nkp'),
          Key('chip_reg'),
          Key('chip_web'),
        ]) {
          final textWidget = tester.widget<Text>(
            find.descendant(of: find.byKey(key), matching: find.byType(Text)),
          );
          expect(textWidget.style?.fontFamily, 'monospace');
          expect(
            textWidget.style?.fontFamilyFallback,
            GroundingCitationChipWidget.monospaceFontFallback,
          );
        }

        // Localized EN / ने tooltips
        final statuteTooltip = tester.widget<Tooltip>(
          find.descendant(
            of: find.byKey(const Key('chip_statute')),
            matching: find.byType(Tooltip),
          ),
        );
        expect(statuteTooltip.message, 'Tap to verify legal source');

        final nkpTooltip = tester.widget<Tooltip>(
          find.descendant(
            of: find.byKey(const Key('chip_nkp')),
            matching: find.byType(Tooltip),
          ),
        );
        expect(
          nkpTooltip.message,
          'कानुनी स्रोत प्रमाणित गर्न थिच्नुहोस्',
        );
      },
    );
  });

  group('US-29 Widget — Interactive Grounding Chips & Inspector Sheet', () {
    for (final vp in viewports) {
      testWidgets(
        'renders cluster & takeaway chips, opens GroundingCitationInspectorSheet, copies, verifies across reload, toggles EN/ने, and dismisses via X/scrim/drag (${vp.label})',
        (WidgetTester tester) async {
          configureViewport(tester, vp.size);

          String? copiedClipboardText;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'Clipboard.setData') {
                  copiedClipboardText = (call.arguments as Map)['text']
                      ?.toString();
                }
                return null;
              });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });

          final sharedStore = InMemoryKeyValueStore();
          final uid = 'uid_us29_widget_${vp.size.width.toInt()}';
          final chatId = 'chat_us29_widget_${vp.size.width.toInt()}';

          const answerText = '''
Under the **Muluki Dewani 2074** and Supreme Court precedent [NKP 2078 Decision #10245]:

01. **Deposit Refund**: Landlords must refund security deposits upon lawful handover [Muluki Dewani 2074, Sec. 391].
02. **Advance Notice**: Written notice is mandatory before eviction [NKP 2078 Decision #10245].

Note: This summary is general statutory guidance under Nepalese law.
''';

          final db1 = PromptDatabaseService(
            store: sharedStore,
            firestoreProvider: () => null,
            defaultUserId: uid,
          );
          final backend1 = PromptBackendService(
            databaseService: db1,
            userId: uid,
            initialChatId: chatId,
            transport: (query, language, modality, history) async {
              return PromptRagReply(
                answer: answerText,
                language: language,
                citations: const <String>[
                  'Muluki Dewani 2074, Sec. 391',
                  'NKP 2078 Decision #10245',
                ],
                groundingChips: const <GroundingCitationChip>[
                  GroundingCitationChip(
                    id: 'chip_391',
                    label: 'Muluki Dewani 2074, Sec. 391',
                    displayBadge: 'Muluki Dewani 2074, Sec. 391',
                    sourceType: GroundingSourceType.statute,
                    actName: 'Muluki Dewani 2074',
                    sectionNum: '391',
                    chunkId: 'chunk_391',
                    docId: 'doc_muluki_2074',
                    snippet:
                        'Landlord shall return refundable security deposit (dharauti) after deducting verified dues.',
                    retrievalSources: <String>[
                      'dense',
                      'bm25',
                      'section_exact',
                    ],
                    score: 0.942,
                  ),
                  GroundingCitationChip(
                    id: 'chip_10245',
                    label: 'NKP 2078 Decision #10245',
                    displayBadge: 'NKP 2078 Decision #10245',
                    sourceType: GroundingSourceType.nkpPrecedent,
                    actName: 'NKP 2078',
                    decisionNumber: '10245',
                    chunkId: 'chunk_10245',
                    docId: 'doc_nkp_2078',
                    snippet:
                        'Supreme Court held 35-day written notice is mandatory under Chapter 9.',
                    retrievalSources: <String>['dense', 'bm25'],
                    score: 0.905,
                  ),
                ],
              );
            },
          );
          addTearDown(backend1.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.np',
                userId: uid,
                promptBackendService: backend1,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.enterText(
            find.byKey(const Key('us17_prompt_text_field')),
            'Explain security deposit refund and NKP eviction rules',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('us17_send_button')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(backend1.messages.length, 2);
          final assistantId = backend1.messages[1].id;

          // Verify cluster chips below summary + takeaway chips in StatutoryTakeawaysSection
          final clusterFinder = find.byKey(
            Key('grounding_chips_cluster_$assistantId'),
          );
          await scrollToAndExpectVisible(tester, clusterFinder);

          final chip0Finder = find.byKey(Key('us17_citation_${assistantId}_0'));
          final chip1Finder = find.byKey(Key('us17_citation_${assistantId}_1'));
          expect(chip0Finder, findsOneWidget);
          expect(chip1Finder, findsOneWidget);

          final chip0Text = tester.widget<Text>(
            find.descendant(of: chip0Finder, matching: find.byType(Text)),
          );
          expect(chip0Text.data, 'Muluki Dewani 2074, Sec. 391');
          expect(chip0Text.style?.fontFamily, 'monospace');

          final chip1Text = tester.widget<Text>(
            find.descendant(of: chip1Finder, matching: find.byType(Text)),
          );
          expect(chip1Text.data, 'NKP 2078 Decision #10245');
          expect(chip1Text.style?.fontFamily, 'monospace');

          final takeawayChip1 = find.byKey(
            Key('statutory_takeaway_citation_${assistantId}_1'),
          );
          await scrollToAndExpectVisible(tester, takeawayChip1);
          final takeawayChip1Text = tester.widget<Text>(
            find.descendant(of: takeawayChip1, matching: find.byType(Text)),
          );
          expect(takeawayChip1Text.data, 'Muluki Dewani 2074, Sec. 391');
          expect(takeawayChip1Text.style?.fontFamily, 'monospace');

          // 1) Tap chip inside grounding cluster -> opens GroundingCitationInspectorSheet (statute)
          await scrollToAndExpectVisible(tester, chip0Finder);
          await tester.tap(chip0Finder);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final sheetFinder = find.byKey(
            const Key('grounding_citation_inspector_sheet'),
          );
          expect(sheetFinder, findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_source_badge')),
              matching: find.text('STATUTE'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_verified_stamp')),
              matching: find.text('VERIFIED'),
            ),
            findsOneWidget,
          );

          final modalBadgeText = tester.widget<Text>(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_monospace_badge')),
              matching: find.byType(Text),
            ),
          );
          expect(modalBadgeText.data, 'Muluki Dewani 2074, Sec. 391');
          expect(modalBadgeText.style?.fontFamily, 'monospace');

          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.text('Muluki Dewani 2074'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetFinder, matching: find.text('391')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_excerpt_box')),
              matching: find.textContaining('dharauti'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.text('Dense Vector'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.text('BM25 Lexical'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.text('Exact Section'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetFinder, matching: find.text('RRF 0.942')),
            findsOneWidget,
          );

          // Copy citation button copies to clipboard & shows SnackBar
          final copyBtn = find.byKey(
            const Key('grounding_inspector_copy_button'),
          );
          await tester.ensureVisible(copyBtn);
          await tester.tap(copyBtn);
          await tester.pumpAndSettle();
          expect(copiedClipboardText, 'Muluki Dewani 2074, Sec. 391');
          expect(find.text('Citation copied to clipboard'), findsOneWidget);

          // Dismiss #1: Close X button
          await tester.tap(
            find.byKey(const Key('grounding_inspector_close_button')),
          );
          await tester.pumpAndSettle();
          expect(sheetFinder, findsNothing);
          expect(tester.takeException(), isNull);

          // Chip 0 & Takeaway 1 now show verified badge
          expect(
            find.descendant(
              of: chip0Finder,
              matching: find.byIcon(Icons.verified_rounded),
            ),
            findsOneWidget,
          );

          // 2) Tap NKP chip -> verify NKP provenance -> dismiss via scrim tap
          await scrollToAndExpectVisible(tester, chip1Finder);
          await tester.tap(chip1Finder);
          await tester.pumpAndSettle();
          expect(sheetFinder, findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_source_badge')),
              matching: find.text('NKP PRECEDENT'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetFinder, matching: find.text('10245')),
            findsOneWidget,
          );
          await tester.tapAt(const Offset(20, 20));
          await tester.pumpAndSettle();
          expect(sheetFinder, findsNothing);
          expect(tester.takeException(), isNull);

          // 3) Tap takeaway citation chip -> dismiss via drag gesture
          await scrollToAndExpectVisible(tester, takeawayChip1);
          await tester.tap(takeawayChip1);
          await tester.pumpAndSettle();
          expect(sheetFinder, findsOneWidget);

          await tester.drag(
            find.byKey(const Key('grounding_inspector_drag_handle')),
            const Offset(0, 480),
          );
          await tester.pumpAndSettle();
          expect(sheetFinder, findsNothing);
          expect(tester.takeException(), isNull);

          // 4) Toggle EN -> ने and verify inspector sheet localizes cleanly
          await tester.tap(find.byKey(const Key('workspace_menu_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('lang_option_np')));
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(Drawer))).pop();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await scrollToAndExpectVisible(tester, chip1Finder);
          await tester.tap(chip1Finder);
          await tester.pumpAndSettle();
          expect(sheetFinder, findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_source_badge')),
              matching: find.text('नेकाप नजीर'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('grounding_inspector_verified_stamp')),
              matching: find.text('प्रमाणित'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.text('सन्दर्भ कपी गर्नुहोस्'),
            ),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('grounding_inspector_close_button')),
          );
          await tester.pumpAndSettle();

          // 5) Persistence across full workspace & service reload
          final db2 = PromptDatabaseService(
            store: sharedStore,
            firestoreProvider: () => null,
            defaultUserId: uid,
          );
          final backend2 = PromptBackendService(
            databaseService: db2,
            userId: uid,
          );
          addTearDown(backend2.dispose);
          await backend2.loadSession(chatId);

          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('reloaded_us29_${vp.size.width.toInt()}'),
              home: MainWorkspaceScreen(
                userIdentifier: 'citizen@wakil.np',
                userId: uid,
                promptBackendService: backend2,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final reloadedChip0 = find.byKey(
            Key('us17_citation_${assistantId}_0'),
          );
          final reloadedChip1 = find.byKey(
            Key('us17_citation_${assistantId}_1'),
          );
          await scrollToAndExpectVisible(tester, reloadedChip0);
          expect(
            find.descendant(
              of: reloadedChip0,
              matching: find.byIcon(Icons.verified_rounded),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: reloadedChip1,
              matching: find.byIcon(Icons.verified_rounded),
            ),
            findsOneWidget,
          );
        },
      );
    }
  });
}
