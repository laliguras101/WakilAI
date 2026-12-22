import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';
import 'package:wakil_ai/services/canvas_database_service.dart';
import 'package:wakil_ai/services/session_service.dart';
import 'package:wakil_ai/services/statute_cache_service.dart';

void main() {
  group('StatuteCacheService (US-30)', () {
    test('caches remote lookup and falls back cleanly offline', () async {
      final store = InMemoryKeyValueStore();
      var remoteCalls = 0;
      final cache = StatuteCacheService(
        store: store,
        transport: (citation) async {
          remoteCalls += 1;
          return StatuteReference(
            id: 'remote_1',
            citationLabel: citation,
            actName: 'Custom Nepal Act 2080',
            actNo: 'Act No. 9 of 2080 BS',
            chapter: 'Chapter 2',
            sectionNumber: '12',
            sectionTitle: 'Custom Clause',
            verbatimNepali: 'दफा १२ — विशेष व्यवस्था।',
            authorizedEnglish: 'Section 12 — Special Provision.',
          );
        },
      );

      final first = await cache.resolve(
        'Custom Nepal Act 2080, Sec. 12',
        fetchRemote: true,
      );
      expect(first.isVerified, isTrue);
      expect(remoteCalls, 1);

      final second = await cache.resolve(
        'Custom Nepal Act 2080, Sec. 12',
        fetchRemote: true,
      );
      expect(second.id, 'remote_1');
      expect(remoteCalls, 1);
    });
  });

  group('CanvasDatabaseService & DraftingCanvasDocument (US-34)', () {
    test('matches LegalDocument Firestore blueprint fields', () {
      final doc = DraftingCanvasDocument.starter(
        id: 'canvas_test_1',
        userId: 'user_rishav',
      );
      final map = doc.toFirestoreMap();
      expect(
        map.keys,
        containsAll(<String>[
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
        ]),
      );
      expect(map.containsKey('id'), isFalse);
      expect(DraftingCanvasDocument.fromJson(doc.toJson()), equals(doc));
    });

    test('appends statutory quote and deduplicates repeated inserts', () async {
      final store = InMemoryKeyValueStore();
      final canvasDb = CanvasDatabaseService(
        store: store,
        firestoreProvider: () => null,
        defaultUserId: 'user_rishav',
      );
      final statute = NepalStatuteCatalog.lookup('Muluki Dewani 2074, Sec. 391');

      final first = await canvasDb.insertCitationQuote(
        statute,
        languageTab: StatuteLanguageTab.english,
      );
      expect(first.inserted, isTrue);
      expect(first.document.disputeText, contains('Muluki Dewani 2074, Sec. 391'));

      final second = await canvasDb.insertCitationQuote(
        statute,
        languageTab: StatuteLanguageTab.english,
      );
      expect(second.inserted, isFalse);

      final nepali = await canvasDb.insertCitationQuote(
        statute,
        languageTab: StatuteLanguageTab.nepali,
      );
      expect(nepali.inserted, isTrue);
      expect(nepali.document.disputeText, contains('दफा ३९१'));

      final nkp = NepalStatuteCatalog.lookup('NKP 2078 Decision #10245');
      final withPrecedent = await canvasDb.insertCitationQuote(
        nkp,
        languageTab: StatuteLanguageTab.english,
      );
      expect(withPrecedent.inserted, isTrue);
      expect(
        withPrecedent.document.disputeText,
        contains('Supreme Court of Nepal (NKP)'),
      );
      expect(
        withPrecedent.document.disputeText,
        contains('Muluki Dewani 2074, Sec. 391'),
      );
    });
  });
}
