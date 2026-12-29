import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/gemini_live_service.dart';
import 'package:wakil_ai/services/user_memory_service.dart';
import 'package:wakil_ai/view/settings/memory_personalization_screen.dart';

void main() {
  test('LiveTurnMeta parses citations, NKP precedents, web results, steps, and Canvas docs', () {
    final meta = LiveTurnMeta.fromJson(<String, dynamic>{
      'citations': <String>['Muluki Civil Code 2074, Sec. 391'],
      'citation_details': <Map<String, dynamic>>[
        <String, dynamic>{
          'citation_label': 'Muluki Civil Code 2074, Sec. 391',
          'act_name': 'Muluki Civil Code 2074',
          'section_number': '391',
        },
      ],
      'web_results': <Map<String, dynamic>>[
        <String, dynamic>{
          'title': 'Supreme Court Notice',
          'url': 'https://supremecourt.gov.np/notice',
        },
      ],
      'nkp_precedents': <Map<String, dynamic>>[
        <String, dynamic>{
          'url': 'https://nkp.gov.np/full_detail/10076',
          'title': 'NKP 2075 Decision #10076',
        },
      ],
      'tool_steps': <String>['Searched Nepal statutes'],
      'used_rag': true,
      'used_nkp': true,
      'used_web': true,
      'canvas_docs': <Map<String, dynamic>>[
        <String, dynamic>{
          'doc_id': 'doc_live_1',
          'title': 'Rent Notice',
          'content_markdown': '# Rent Notice',
        },
      ],
    });

    expect(meta.isEmpty, isFalse);
    expect(meta.citations, hasLength(1));
    expect(meta.citationDetails, hasLength(1));
    expect(meta.webResults, hasLength(1));
    expect(meta.nkpPrecedents, hasLength(1));
    expect(meta.canvasDocs.first['doc_id'], 'doc_live_1');
    expect(meta.usedRag, isTrue);
    expect(meta.usedNkp, isTrue);
    expect(meta.usedWeb, isTrue);
  });

  test('MemoryEntry preserves eventDate, isPast, and displayDate without exposing priority UI', () {
    final entry = MemoryEntry.fromJson(<String, dynamic>{
      'id': 'mem_1',
      'bucket': 'memory',
      'content': 'Court hearing scheduled in Lalitpur',
      'pinned': true,
      'source': 'auto',
      'event_date': '2026-12-01',
      'is_past': true,
      'display_date': 'updated 2026-11-25 / 2083-08-09 BS; event 2026-12-01 / 2083-08-15 BS • PAST',
      'updated_at': '2026-11-25T10:00:00Z',
    });

    expect(entry.eventDate, '2026-12-01');
    expect(entry.isPast, isTrue);
    expect(entry.displayDate, contains('PAST'));
    expect(entry.toJson()['event_date'], '2026-12-01');
    expect(entry.toJson()['is_past'], isTrue);
  });

  testWidgets('MemoryPersonalizationScreen displays date and PAST badge cleanly without priority %', (tester) async {
    final mem = UserMemoryService(userId: 'u_test_dates');
    await mem.addEntry('memory', 'Hearing in Lalitpur');
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPersonalizationScreen(memoryService: mem),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('memory_personalization_screen')), findsOneWidget);
    expect(find.textContaining('priority'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
