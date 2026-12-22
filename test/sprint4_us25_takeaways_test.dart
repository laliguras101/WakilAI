import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakil_ai/services/services.dart';

void main() {
  group('US-25 Unit — StatutoryTakeaway Domain Model', () {
    test(
      'supports camelCase and FastAPI snake_case JSON round-trip, zero-padded code, equality, and copyWith',
      () {
        const camel = StatutoryTakeaway(
          index: 1,
          code: '01',
          title: 'Written Agreement',
          summary:
              'Residential leases exceeding NPR 20,000 per month require a written agreement.',
          citation: 'Muluki Civil Code 2074, Sec. 386',
          highlightTag: 'NPR 20,000',
        );

        final camelJson = camel.toJson();
        expect(camelJson, <String, dynamic>{
          'index': 1,
          'code': '01',
          'title': 'Written Agreement',
          'summary':
              'Residential leases exceeding NPR 20,000 per month require a written agreement.',
          'citation': 'Muluki Civil Code 2074, Sec. 386',
          'highlightTag': 'NPR 20,000',
        });
        expect(StatutoryTakeaway.fromJson(camelJson), equals(camel));
        expect(StatutoryTakeaway.fromJson(camelJson).hashCode, camel.hashCode);

        // FastAPI snake_case payload (`highlight_tag`, `citation_label`) + Devanagari code normalization
        final snakeTakeaway1 = StatutoryTakeaway.fromJson(<String, dynamic>{
          'index': 1,
          'code': '०१',
          'title': '  Notice Period  ',
          'summary': 'Give 35-day notice prior to eviction. ',
          'citation_label': 'Muluki Civil Code 2074, Sec. 392',
          'highlight_tag': '35-day notice',
        });
        expect(snakeTakeaway1.index, 1);
        expect(snakeTakeaway1.code, '01');
        expect(snakeTakeaway1.title, 'Notice Period');
        expect(snakeTakeaway1.summary, 'Give 35-day notice prior to eviction.');
        expect(snakeTakeaway1.citation, 'Muluki Civil Code 2074, Sec. 392');
        expect(snakeTakeaway1.highlightTag, '35-day notice');

        final numbered2 = StatutoryTakeaway.numbered(
          index: 2,
          code: '2',
          title: '  Cure Window  ',
          summary: 'Tenant gets a 15-day cure window to clear rent arrears.',
          citation: '   ',
          highlightTag: '15-day cure window',
        );
        expect(numbered2.index, 2);
        expect(numbered2.code, '02');
        expect(numbered2.citation, isNull);
        expect(numbered2.highlightTag, '15-day cure window');

        final numbered3 = StatutoryTakeaway.fromJson(
          <String, dynamic>{
            'code': '०३',
            'title': 'Deposit Return',
            'summary': 'Refund deposit after handover.',
          },
          fallbackIndex: 3,
        );
        expect(numbered3.index, 3);
        expect(numbered3.code, '03');

        expect(StatutoryTakeaway.formatCode(0), '01');
        expect(StatutoryTakeaway.formatCode(3), '03');
        expect(StatutoryTakeaway.normalizeCode('०२'), '02');
        expect(StatutoryTakeaway.normalizeCode(null, fallbackIndex: 4), '04');

        // copyWith updates code when index changes and supports clearing optional fields
        final updated = camel.copyWith(
          index: 2,
          title: 'Updated Title',
          clearCitation: true,
          clearHighlightTag: true,
        );
        expect(updated.index, 2);
        expect(updated.code, '02');
        expect(updated.title, 'Updated Title');
        expect(updated.summary, camel.summary);
        expect(updated.citation, isNull);
        expect(updated.highlightTag, isNull);
        expect(updated, isNot(equals(camel)));
      },
    );
  });

  group('US-25 Unit — StatutoryTakeawayParser EN/NP & Highlight Detection', () {
    test(
      'parses explicit 01./1./1) and Nepali Devanagari १./०१. numbered formats',
      () {
        const enZeroPadded = '''
Under the Muluki Civil Code 2074, landlords and tenants must observe these rules:

01. **Written Lease**: Monthly rent above NPR 20,000 requires a written contract [Muluki Civil Code 2074, Sec. 386].
02. **Advance Eviction Notice**: Landlords must issue a 35-day written notice before vacating [Muluki Civil Code 2074, Sec. 394].
03. **Cure Period**: A 15-day cure window applies to rent arrears before termination [Muluki Civil Code 2074, Sec. 394].

Note: This is general legal reference under Nepalese statutes, not formal legal advocacy.
''';
        final splitEn = StatutoryTakeawayParser.splitContent(enZeroPadded);
        expect(
          splitEn.leadSummary,
          'Under the Muluki Civil Code 2074, landlords and tenants must observe these rules:',
        );
        expect(
          splitEn.disclaimerNote,
          'Note: This is general legal reference under Nepalese statutes, not formal legal advocacy.',
        );
        expect(splitEn.takeaways.length, 3);
        expect(splitEn.takeaways.map((t) => t.code), <String>['01', '02', '03']);
        expect(splitEn.takeaways[0].title, 'Written Lease');
        expect(
          splitEn.takeaways[0].citation,
          'Muluki Civil Code 2074, Sec. 386',
        );
        expect(splitEn.takeaways[0].highlightTag, 'NPR 20,000');
        expect(splitEn.takeaways[1].highlightTag, '35-day notice');
        expect(splitEn.takeaways[2].highlightTag, '15-day cure window');
        expect(splitEn.takeaways[2].summary, isNot(contains('Note:')));

        const enNumericVariants = '''
1. **Contract Registration**: Leases exceeding NPR 20,000 should be documented in writing.
2) **Notice Window**: Give 35-day notice before termination.
''';
        final parsedNumeric = StatutoryTakeawayParser.parse(enNumericVariants);
        expect(parsedNumeric.map((t) => t.code), <String>['01', '02']);
        expect(parsedNumeric[0].title, 'Contract Registration');
        expect(parsedNumeric[0].highlightTag, 'NPR 20,000');
        expect(parsedNumeric[1].title, 'Notice Window');
        expect(parsedNumeric[1].highlightTag, '35-day notice');

        const npDevanagariZeroPadded = '''
नेपालको प्रचलित कानुनअनुसार मुख्य बुँदाहरू:

०१. **लिखित सम्झौता**: मासिक रु. २०,००० भन्दा बढी बहालमा लिखित सम्झौता अनिवार्य हुन्छ [मुलुकी देवानी संहिता, २०७४, दफा ३८६]।
०२. **सूचना म्याद**: घर खाली गराउनुअघि कम्तीमा ३५ दिनको लिखित सूचना दिनुपर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।
०३. **सुधार अवसर**: बक्यौता बुझाउन १५ दिनको म्याद दिनुपर्ने व्यवस्था छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।

नोट: यो सामान्य कानुनी जानकारी मात्र हो।
''';
        final splitNp = StatutoryTakeawayParser.splitContent(
          npDevanagariZeroPadded,
        );
        expect(
          splitNp.leadSummary,
          'नेपालको प्रचलित कानुनअनुसार मुख्य बुँदाहरू:',
        );
        expect(splitNp.disclaimerNote, 'नोट: यो सामान्य कानुनी जानकारी मात्र हो।');
        expect(splitNp.takeaways.length, 3);
        expect(splitNp.takeaways.map((t) => t.code), <String>['01', '02', '03']);
        expect(splitNp.takeaways[0].title, 'लिखित सम्झौता');
        expect(
          splitNp.takeaways[0].citation,
          'मुलुकी देवानी संहिता, २०७४, दफा ३८६',
        );
        expect(splitNp.takeaways[0].highlightTag, 'रु. २०,०००');
        expect(splitNp.takeaways[1].highlightTag, '३५ दिन');
        expect(splitNp.takeaways[2].highlightTag, '१५ दिन');

        const npSingleDigit = '''
१. **बहाल वृद्धि**: घरधनीले २ वर्ष पूरा भएपछि मात्र भाडा वृद्धि गर्न सक्नेछन् [दफा ३९१]।
२. **अग्रिम सूचना**: बहाल अन्त्य गर्दा ३५ दिनको लिखित सूचना दिनुपर्दछ [दफा ३९२]।
''';
        final parsedNpSingle = StatutoryTakeawayParser.parse(npSingleDigit);
        expect(parsedNpSingle.map((t) => t.code), <String>['01', '02']);
        expect(parsedNpSingle[0].highlightTag, '२ वर्ष');
        expect(parsedNpSingle[1].highlightTag, '३५ दिन');
      },
    );

    test(
      'parses inline (1)/(१) clauses and guards against Section 391 (1) and (2) false splits',
      () {
        const enInline =
            'Under Muluki Civil Code 2074, key mandates are: '
            '(1) **Written Contract**: Mandatory above NPR 20,000 per month [Muluki Civil Code 2074, Sec. 386]; '
            '(2) **Notice Period**: Serve a 35-day notice before eviction [Muluki Civil Code 2074, Sec. 394]; and '
            '(3) **Cure Window**: Provide a 15-day cure window for overdue rent [Muluki Civil Code 2074, Sec. 394].';
        final splitInlineEn = StatutoryTakeawayParser.splitContent(enInline);
        expect(
          splitInlineEn.leadSummary,
          'Under Muluki Civil Code 2074, key mandates are:',
        );
        expect(splitInlineEn.takeaways.length, 3);
        expect(splitInlineEn.takeaways.map((t) => t.code), <String>[
          '01',
          '02',
          '03',
        ]);
        expect(splitInlineEn.takeaways[0].highlightTag, 'NPR 20,000');
        expect(splitInlineEn.takeaways[1].highlightTag, '35-day notice');
        expect(splitInlineEn.takeaways[2].highlightTag, '15-day cure window');

        const npInline =
            'मुख्य कानुनी व्यवस्थाहरू: '
            '(१) **सूचना म्याद**: घरधनीले ३५ दिनको लिखित सूचना दिनुपर्छ [दफा ३९२]; र '
            '(२) **बहाल सीमा**: मासिक रु. २०,००० माथि लिखित सम्झौता चाहिन्छ [दफा ३८६]।';
        final splitInlineNp = StatutoryTakeawayParser.splitContent(npInline);
        expect(splitInlineNp.takeaways.length, 2);
        expect(splitInlineNp.takeaways.map((t) => t.code), <String>['01', '02']);
        expect(splitInlineNp.takeaways[0].highlightTag, '३५ दिन');
        expect(splitInlineNp.takeaways[1].highlightTag, 'रु. २०,०००');

        // Non-split guards for statutory subsection references
        expect(
          StatutoryTakeawayParser.parse(
            'See Section 391 (1) and (2) for statutory exceptions.',
          ),
          isEmpty,
        );
        expect(
          StatutoryTakeawayParser.parse(
            'Under Section 391(1) and Section 391(2), rent adjustments require consent.',
          ),
          isEmpty,
        );
        expect(
          StatutoryTakeawayParser.parse(
            'दफा ३९१ (१) र (२) बमोजिम बहाल शर्त लागू हुन्छ।',
          ),
          isEmpty,
        );
      },
    );

    test(
      'formatWithTakeaways produces canonical markdown that round-trips cleanly through splitContent',
      () {
        const items = <StatutoryTakeaway>[
          StatutoryTakeaway(
            index: 1,
            code: '01',
            title: 'Written Lease',
            summary: 'Monthly rent above NPR 20,000 requires a written lease.',
            citation: 'Muluki Civil Code 2074, Sec. 386',
            highlightTag: 'NPR 20,000',
          ),
          StatutoryTakeaway(
            index: 2,
            code: '02',
            title: 'Vacate Notice',
            summary: 'Serve a 35-day notice before evicting a tenant.',
            citation: 'Muluki Civil Code 2074, Sec. 394',
            highlightTag: '35-day notice',
          ),
        ];

        final formatted = StatutoryTakeawayParser.formatWithTakeaways(
          'Key tenancy obligations under Nepalese law:',
          items,
          disclaimerNote: 'Note: General statutory reference only.',
        );

        expect(
          formatted,
          contains(
            '01. **Written Lease**: Monthly rent above NPR 20,000 requires a written lease [Muluki Civil Code 2074, Sec. 386].',
          ),
        );
        expect(
          formatted,
          contains(
            '02. **Vacate Notice**: Serve a 35-day notice before evicting a tenant [Muluki Civil Code 2074, Sec. 394].',
          ),
        );
        expect(formatted, endsWith('Note: General statutory reference only.'));

        final roundTrip = StatutoryTakeawayParser.splitContent(formatted);
        expect(
          roundTrip.leadSummary,
          'Key tenancy obligations under Nepalese law:',
        );
        expect(
          roundTrip.disclaimerNote,
          'Note: General statutory reference only.',
        );
        expect(roundTrip.takeaways, equals(items));
      },
    );

    test('detectHighlightTag detects EN and NP deadlines and monetary caps', () {
      expect(
        StatutoryTakeawayParser.detectHighlightTag(
          'Landlord must give a 35-day written notice prior to termination.',
        ),
        '35-day notice',
      );
      expect(
        StatutoryTakeawayParser.detectHighlightTag(
          'Tenant receives a 15-day cure window to pay overdue rent.',
        ),
        '15-day cure window',
      );
      expect(
        StatutoryTakeawayParser.detectHighlightTag(
          'Written lease required above NPR 20,000 per month.',
        ),
        'NPR 20,000',
      );
      expect(
        StatutoryTakeawayParser.detectHighlightTag(
          'कम्तीमा ३५ दिन अगावै लिखित सूचना दिनुपर्दछ।',
        ),
        '३५ दिन',
      );
      expect(
        StatutoryTakeawayParser.detectHighlightTag(
          'मासिक रु. २०,००० भन्दा बढी बहालमा लिखित सम्झौता अनिवार्य छ।',
        ),
        'रु. २०,०००',
      );
      expect(
        StatutoryTakeawayParser.detectHighlightTag('No deadline mentioned here.'),
        isNull,
      );
    });
  });

  group('US-25 Unit — PromptModels & 9-Field Firestore Serialization', () {
    test(
      'PromptRagReply.fromChatResponseJson and PromptMessageRecord preserve takeaways locally while omitting from Firestore map',
      () {
        final reply = PromptRagReply.fromChatResponseJson(<String, dynamic>{
          'answer': 'Residential tenancy guidance under Muluki Civil Code 2074.',
          'language': 'EN',
          'provider': 'gemini',
          'model': 'gemini-2.5-flash',
          'used_rag': true,
          'used_web_search': false,
          'citations': <dynamic>[
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 386',
            },
            <String, dynamic>{
              'citation_label': 'Muluki Civil Code 2074, Sec. 394',
            },
          ],
          'takeaways': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 1,
              'code': '01',
              'title': 'Written Agreement',
              'summary': 'Written contract mandatory above NPR 20,000.',
              'citation_label': 'Muluki Civil Code 2074, Sec. 386',
              'highlight_tag': 'NPR 20,000',
            },
            <String, dynamic>{
              'index': 2,
              'code': '02',
              'title': 'Vacate Notice',
              'summary': 'Landlord must serve a 35-day notice.',
              'citation': 'Muluki Civil Code 2074, Sec. 394',
              'highlight_tag': '35-day notice',
            },
          ],
        });

        expect(reply.takeaways.length, 2);
        expect(reply.takeaways[0].code, '01');
        expect(reply.takeaways[0].highlightTag, 'NPR 20,000');
        expect(
          reply.takeaways[0].citation,
          'Muluki Civil Code 2074, Sec. 386',
        );
        expect(reply.takeaways[1].code, '02');
        expect(reply.takeaways[1].highlightTag, '35-day notice');

        // Fallback parsing when backend `takeaways` field is omitted
        final fallbackParsedReply = PromptRagReply.fromChatResponseJson(
          <String, dynamic>{
            'answer':
                '01. **Cure Window**: Tenant has a 15-day cure window [Muluki Civil Code 2074, Sec. 394].',
            'language': 'EN',
            'citations': const <String>['Muluki Civil Code 2074, Sec. 394'],
          },
        );
        expect(fallbackParsedReply.takeaways.length, 1);
        expect(fallbackParsedReply.takeaways.first.code, '01');
        expect(
          fallbackParsedReply.takeaways.first.highlightTag,
          '15-day cure window',
        );

        final createdAt = DateTime.utc(2026, 12, 7, 10, 0, 0);
        final record = PromptMessageRecord(
          id: 'msg_prompt_1',
          userId: 'uid_us25',
          chatId: 'chat_us25',
          sender: 'ASSISTANT',
          content: reply.answer,
          citations: reply.citations,
          takeaways: reply.takeaways,
          createdAt: createdAt,
        );

        final localJson = record.toJson();
        expect(localJson['takeaways'], isA<List<dynamic>>());
        expect((localJson['takeaways'] as List).length, 2);

        final firestoreMap = record.toFirestoreMap();
        expect(firestoreMap.containsKey('takeaways'), isFalse);

        final restored = PromptMessageRecord.fromJson(localJson);
        expect(restored.takeaways, equals(reply.takeaways));
        expect(restored, equals(record));
      },
    );

    test(
      'ChatMessage.toFirestoreCreate retains exact 9 firestore.rules keys while toJson/fromJson round-trip takeaways',
      () {
        final createdAt = DateTime.utc(2026, 12, 7, 10, 30, 0);
        const content = '''
Key rules under Muluki Dewani Samhita 2074:
01. **Written Lease**: Monthly rent above NPR 20,000 requires a written lease [Muluki Civil Code 2074, Sec. 386].
02. **35-Day Notice**: Serve a 35-day notice prior to eviction [Muluki Civil Code 2074, Sec. 394].
''';

        final message = ChatMessage(
          id: 'msg_fs_1',
          userId: 'uid_fs_1',
          chatId: 'chat_fs_1',
          sender: 'ASSISTANT',
          content: content,
          citations: const <String>[
            'Muluki Civil Code 2074, Sec. 386',
            'Muluki Civil Code 2074, Sec. 394',
          ],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: createdAt,
        );

        expect(message.takeaways.length, 2);
        expect(message.takeaways.map((t) => t.code), <String>['01', '02']);

        final firestoreCreate = message.toFirestoreCreate(
          useServerTimestamp: false,
        );
        expect(
          firestoreCreate.keys.toSet(),
          equals(<String>{
            'userId',
            'chatId',
            'sender',
            'content',
            'citations',
            'hasCanvasDoc',
            'canvasDocId',
            'flagged',
            'createdAt',
          }),
        );
        expect(firestoreCreate.containsKey('takeaways'), isFalse);
        expect(firestoreCreate.containsKey('id'), isFalse);
        expect(firestoreCreate['createdAt'], isA<Timestamp>());

        // Local JSON preserves explicit takeaways; Firestore doc map without takeaways still hydrates from content
        final localJson = message.toJson();
        expect(localJson['takeaways'], isA<List<dynamic>>());
        expect(
          ChatMessage.fromJson(localJson).takeaways,
          equals(message.takeaways),
        );

        final firestoreDocWithoutTakeaways = <String, dynamic>{
          ...firestoreCreate,
          'id': 'msg_fs_1',
        };
        final hydratedFromFirestore = ChatMessage.fromJson(
          firestoreDocWithoutTakeaways,
          idOverride: 'msg_fs_1',
        );
        expect(hydratedFromFirestore.takeaways.length, 2);
        expect(hydratedFromFirestore.takeaways[0].highlightTag, 'NPR 20,000');
        expect(hydratedFromFirestore.takeaways[1].highlightTag, '35-day notice');
      },
    );

    test(
      'ChatHistoryService backend replies emit numbered 01./०१. takeaways',
      () async {
        const enAnswer =
            '**Residential Tenancy & House Rent (Gharbahal) under Nepal Law**:\n'
            '01. **Written Agreement**: Leases exceeding NPR 20,000/month require a written contract [Muluki Civil Code 2074, Sec. 386].\n'
            '02. **Rent & Security Deposit**: Tenants must pay agreed rent on time; landlords must refund deposits after lawful handover [Muluki Civil Code 2074, Sec. 391].\n'
            '03. **35-Day Notice**: Early termination requires prior 35-day written notice and a 15-day cure window for rent arrears [Muluki Civil Code 2074, Sec. 394].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.';
        const npAnswer =
            'नेपालको प्रचलित **मुलुकी देवानी संहिता, २०७४ (भाग ४, परिच्छेद ९ — घरबहाल सम्बन्धी व्यवस्था)** अनुसार:\n'
            '०१. **लिखित सम्झौता**: मासिक रु. २०,००० वा सोभन्दा बढी भाडा हुने आवासीय वा व्यावसायिक बहालमा लिखित सम्झौता अनिवार्य हुन्छ [मुलुकी देवानी संहिता, २०७४, दफा ३८६]।\n'
            '०२. **बहाल भुक्तानी र धरौटी**: बहालवालाले समयमै भाडा बुझाउनुपर्छ र घर खाली गरेपछि धरौटी फिर्ता हुनुपर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९१]।\n'
            '०३. **३५ दिनको लिखित सूचना**: कम्तीमा ३५ दिनको लिखित सूचना आवश्यक पर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।';
        final chatService = ChatHistoryService.localFallback(
          queryResponder: ({required query, required history, required language}) async {
            final isNp = language == 'NP';
            return (
              answer: isNp ? npAnswer : enAnswer,
              citations: isNp
                  ? const <String>['मुलुकी देवानी संहिता, २०७४, दफा ३८६']
                  : const <String>['Muluki Civil Code 2074, Sec. 386'],
              language: isNp ? 'NP' : 'EN',
            );
          },
        );

        final enTurn = await chatService.appendTurn(
          'uid_fallback_takeaways',
          '',
          'Analyze residential house rent and deposit rules in Nepal',
          language: 'EN',
        );
        expect(enTurn.assistantMessage.content, contains('01. **'));
        expect(enTurn.assistantMessage.content, contains('02. **'));
        expect(enTurn.assistantMessage.takeaways.length, greaterThanOrEqualTo(3));
        expect(
          enTurn.assistantMessage.takeaways.map((t) => t.code).take(3),
          <String>['01', '02', '03'],
        );
        expect(
          enTurn.assistantMessage.takeaways.any((t) => t.highlightTag == 'NPR 20,000'),
          isTrue,
        );
        expect(
          enTurn.assistantMessage.takeaways.any((t) => t.highlightTag == '35-day notice'),
          isTrue,
        );

        final npTurn = await chatService.appendTurn(
          'uid_fallback_takeaways',
          '',
          'नेपालमा घरबहाल र धरौटी फिर्ता कानुन के छ?',
          language: 'NP',
        );
        expect(npTurn.assistantMessage.content, contains('०१. **'));
        expect(npTurn.assistantMessage.content, contains('०२. **'));
        expect(npTurn.assistantMessage.takeaways.length, greaterThanOrEqualTo(3));
        expect(
          npTurn.assistantMessage.takeaways.map((t) => t.code).take(3),
          <String>['01', '02', '03'],
        );
        expect(
          npTurn.assistantMessage.takeaways.any((t) => t.highlightTag == 'रु. २०,०००'),
          isTrue,
        );
        expect(
          npTurn.assistantMessage.takeaways.any((t) => t.highlightTag == '३५ दिन'),
          isTrue,
        );
      },
    );
  });
}
