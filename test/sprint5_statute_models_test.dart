import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/models/prompt_models.dart';

void main() {
  group('StatuteReference & NkpPrecedentNote (US-30, US-32)', () {
    test('round-trips JSON cleanly with precedent note', () {
      const original = StatuteReference(
        id: 'test_391',
        citationLabel: 'Muluki Dewani 2074, Sec. 391',
        actName: 'Muluki Civil Code, 2074',
        actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
        actNo: 'Act No. 32 of 2074 BS',
        chapter: 'Part 5, Chapter 9',
        sectionNumber: '391',
        sectionTitle: 'Security Deposit Return',
        verbatimNepali: 'दफा ३९१ — धरौटी रकम फिर्ता।',
        authorizedEnglish: 'Section 391 — Refund of Security Deposit.',
        precedentNote: NkpPrecedentNote(
          decisionId: 'NKP 2078 Decision #10245',
          benchType: 'Division Bench',
          summary: 'Ordinary wear and tear cannot be deducted.',
          nepaliSummary: 'सामान्य क्षति कट्टी गर्न पाइने छैन।',
          yearBs: '2078',
        ),
        sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
      );

      final decoded = StatuteReference.fromJson(original.toJson());
      expect(decoded, equals(original));
      expect(
        decoded.textForTab(StatuteLanguageTab.nepali),
        contains('दफा ३९१'),
      );
      expect(
        decoded.textForTab(StatuteLanguageTab.english),
        contains('Refund of Security Deposit'),
      );
    });

    test('creates unverified fallback for unknown citations', () {
      final stub = StatuteReference.unverifiedFallback('Unknown Act 2099');
      expect(stub.isVerified, isFalse);
      expect(stub.actNo, contains('Pending'));
      expect(stub.kind, CitationKind.statute);
    });
  });

  group('StatuteCitationParser & NepalStatuteCatalog (US-29, US-30)', () {
    test('normalizes Devanagari numerals and parses NKP / statute badges', () {
      expect(StatuteCitationParser.normalizeDigits('३९१'), '391');

      final sec = StatuteCitationParser.parse('मुलुकी देवानी संहिता दफा ३९१');
      expect(sec.kind, CitationKind.statute);
      expect(sec.actKey, 'muluki civil code 2074');
      expect(sec.number, '391');

      final nkp = StatuteCitationParser.parse('[NKP 2078 Decision #10245]');
      expect(nkp.kind, CitationKind.nkpPrecedent);
      expect(nkp.number, '10245');
      expect(StatuteCitationParser.isNkpCitation(nkp.raw), isTrue);
    });

    test('resolves verified entries from offline NepalStatuteCatalog', () {
      final s386 = NepalStatuteCatalog.lookup('Muluki Dewani 2074, Sec. 386');
      expect(s386.isVerified, isTrue);
      expect(s386.sectionNumber, '386');
      expect(s386.precedentNote, isNotNull);

      final nkp = NepalStatuteCatalog.lookup('NKP 2078 Decision #10245');
      expect(nkp.isVerified, isTrue);
      expect(nkp.kind, CitationKind.nkpPrecedent);

      expect(
        NepalStatuteCatalog.hasVerifiedEntry('Imaginary Act 2099, Sec. 12'),
        isFalse,
      );
    });

    test('resolves Constitution Art. 18 and Labour Act Sec. 10 provisions', () {
      final art18 = NepalStatuteCatalog.lookup('Constitution of Nepal 2072, Art. 18');
      expect(art18.isVerified, isTrue);
      expect(art18.sectionNumber, '18');
      expect(art18.precedentNote?.benchType, 'Constitutional Bench');

      final labour10 = NepalStatuteCatalog.lookup('Labour Act 2074, Sec. 10');
      expect(labour10.isVerified, isTrue);
      expect(labour10.actNameNepali, contains('श्रम ऐन'));
    });
  });
}
