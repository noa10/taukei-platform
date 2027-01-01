import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/opening.dart';
import 'package:tauke_merchant/practice_counter.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station.dart';

final profile = ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!;
final scopeJson = <String, dynamic>{
  'schemaVersion': 1,
  'installationId': 'central',
  'outletId': 'outlet-central',
  'staffId': 'clerk',
  'sessionVersion': 1,
  'deviceFingerprint': List.filled(32, 'AA').join(':'),
  'openingEvidenceEligible': true,
};
final scope = OpeningScope.parse(scopeJson, profile);
const intent = OpeningIntent(
  intentId: '10000000-0000-4000-8000-000000000002',
  shiftId: 'morning',
  openingSen: 0,
);
final validEvidence = <String, dynamic>{
  for (final k in [
    'installationId',
    'outletId',
    'staffId',
    'sessionVersion',
    'deviceFingerprint',
  ])
    k: scopeJson[k],
  ...intent.toJson(),
  'openedAt': '2027-01-01T00:00:00.000Z',
  'practice': true,
  'decision': 'COMMITTED',
  'status': 'open',
};
OpeningEvidence evidence([Map<String, dynamic> changes = const {}]) =>
    OpeningEvidence.verify(
      {...validEvidence, ...changes},
      scope: scope,
      intent: intent,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;

  test(
    'typed scope and evidence reject missing, foreign or malformed identity',
    () {
      for (final bad in <Map<String, dynamic>>[
        {'schemaVersion': 2},
        {'installationId': 'other'},
        {'outletId': 'other'},
        {'staffId': ''},
        {'sessionVersion': 1.0},
        {'sessionVersion': 0},
        {'sessionVersion': -1},
        {'sessionVersion': 2147483648},
        {'deviceFingerprint': 'not-a-pin'},
        {'deviceFingerprint': List.filled(32, 'aa').join(':')},
        {'deviceFingerprint': "${scopeJson['deviceFingerprint']}\n"},
        {'openingEvidenceEligible': false},
        {'token': 'not permitted'},
      ]) {
        expect(
          () => OpeningScope.parse({...scopeJson, ...bad}, profile),
          throwsFormatException,
        );
      }
      for (final bad in <Map<String, dynamic>>[
        {'installationId': 'other'},
        {'outletId': 'other'},
        {'staffId': 'other'},
        {'sessionVersion': 2},
        {'sessionVersion': 1.0},
        {'deviceFingerprint': List.filled(32, 'BB').join(':')},
        {'intentId': '10000000-0000-4000-8000-000000000003'},
        {'shiftId': 'MORNING'},
        {'openingSen': 1},
        {'openingSen': 0.0},
        {'openedAt': 'not-a-time'},
        {'openedAt': '2027-02-31T00:00:00Z'},
        {'openedAt': '2027-01-01T00:00:00+03:99'},
        {'practice': false},
        {'decision': 'FENCED_NO_OPENING'},
        {'status': 'unresolved'},
        {'extra': true},
      ]) {
        expect(
          () => evidence(bad),
          throwsFormatException,
          reason: 'rejection: ${bad.keys}',
        );
      }
      expect(
        OpeningScope.parse({...scopeJson, 'sessionVersion': 2147483647}, profile)
            .sessionVersion,
        2147483647,
      );
      expect(evidence().enablesCheckout, true);
      expect(evidence({'status': 'closed'}).enablesCheckout, false);
      final fenced = evidence({
        'decision': 'FENCED_NO_OPENING',
        'status': 'FENCED_NO_OPENING',
      });
      expect(fenced.openingTime, isNull);
      expect(fenced.fenceTime, validEvidence['openedAt']);
    },
  );

  test(
    'real SQLite reopen and monotonic exact CAS; legacy and sale gates',
    () async {
      final dir = Directory.systemTemp.createTempSync('opening-journal-');
      addTearDown(() => dir.deleteSync(recursive: true));
      await databaseFactory.setDatabasesPath(dir.path);
      var db = await openPracticeJournal();
      addTearDown(() => db.close());
      final pending = OpeningRecord.pending(
        profile: profile,
        scope: scope,
        intent: intent,
      );
      var store = OpeningStore(db);
      expect(await store.reserve(pending), true);
      expect(await store.reserve(pending), false);
      expect((await store.read())!.encode(), pending.encode());
      await db.close();
      db = await openPracticeJournal();
      store = OpeningStore(db);
      expect((await store.read())!.encode(), pending.encode());
      final open = await store.resolve(pending, evidence());
      expect(await OpeningStore.saleAllowed(db, open), true);
      await expectLater(store.discard(open), throwsStateError);
      final closed = await store.resolve(open, evidence({'status': 'closed'}));
      expect(await OpeningStore.saleAllowed(db, open), false);
      await expectLater(store.resolve(open, evidence()), throwsStateError);
      expect(() => closed.resolve(evidence()), throwsFormatException);
      expect((await store.read())!.encode(), closed.encode());
      await store.discard(closed);
      expect(await store.read(), isNull);
      await db.insert('pending_opening', {
        'slot': 1,
        'site': 'central',
        'origin': 'pos.example.org',
        'shift': 'old',
        'opening': 500,
        'attempt': 'old',
      });
      expect(await store.reserve(pending), false);
      expect((await db.query('pending_opening')).single['attempt'], 'old');
    },
  );

  test(
    'corrupt persisted rows never authorize sale or get overwritten',
    () async {
      final dir = Directory.systemTemp.createTempSync('corrupt-opening-');
      addTearDown(() => dir.deleteSync(recursive: true));
      await databaseFactory.setDatabasesPath(dir.path);
      final db = await openPracticeJournal();
      addTearDown(db.close);
      final store = OpeningStore(db);
      final pending = OpeningRecord.pending(
        profile: profile,
        scope: scope,
        intent: intent,
      );
      // Records admitted by the former parser remain held byte-for-byte;
      // strict validation must never silently normalize or rebind them.
      final original = jsonDecode(pending.encode()) as Map<String, dynamic>;
      final malformed = [
        '{malformed',
        for (final bad in [
          {'sessionVersion': 0},
          {'deviceFingerprint': List.filled(32, 'aa').join(':')},
        ])
          jsonEncode({...original, 'scope': {...scopeJson, ...bad}}),
      ];
      for (final raw in malformed) {
        await db.insert('opening_intent', {'slot': 1, 'record': raw});
        await expectLater(store.read(), throwsFormatException);
        expect(await store.reserve(pending), false);
        expect(
          await OpeningStore.saleAllowed(db, pending.resolve(evidence())),
          false,
        );
        expect((await db.query('opening_intent')).single['record'], raw);
        await db.delete('opening_intent');
      }
    },
  );

  test(
    'typed channel maps scope/submit/lookup/reconcile and default guard',
    () async {
      final station = StationClient.hardware(profile);
      const channel = MethodChannel('taukei/station');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'post');
        final args = call.arguments as Map;
        expect(args['site'], 'central');
        expect(args['host'], 'pos.example.org');
        expect(args['bearer'], 'test-token');
        final op = args['op'] as String;
        calls.add(op);
        final body = jsonDecode(utf8.decode(args['body']));
        if (op == 'opening-scope') {
          expect(body, isEmpty);
          expect(args.containsKey('expectedFingerprint'), false);
          return jsonEncode(scopeJson);
        }
        expect(body, {
          ...intent.toJson(),
          'expectedScope': {
            'installationId': 'central',
            'outletId': 'outlet-central',
            'staffId': 'clerk',
            'sessionVersion': 1,
            'deviceFingerprint': List.filled(32, 'AA').join(':'),
          },
        });
        expect(args['expectedFingerprint'], scope.deviceFingerprint);
        return jsonEncode(validEvidence);
      });
      if (!practiceEnabled) {
        await expectLater(
          station.openingScope('test-token'),
          throwsFormatException,
        );
        await expectLater(
          station.submitOpening('test-token', scope, intent),
          throwsFormatException,
        );
        await expectLater(
          station.lookupOpening('test-token', scope, intent),
          throwsFormatException,
        );
        await expectLater(
          station.reconcileOpening('test-token', scope, intent),
          throwsFormatException,
        );
        expect(calls, isEmpty);
        return;
      }
      expect(
        (await station.openingScope('test-token')).sameBinding(scope),
        true,
      );
      expect(
        (await station.submitOpening(
          'test-token',
          scope,
          intent,
        )).enablesCheckout,
        true,
      );
      expect(
        (await station.lookupOpening(
          'test-token',
          scope,
          intent,
        )).enablesCheckout,
        true,
      );
      expect(
        (await station.reconcileOpening(
          'test-token',
          scope,
          intent,
        )).enablesCheckout,
        true,
      );
      expect(calls, [
        'opening-scope',
        'opening',
        'opening-lookup',
        'opening-reconcile',
      ]);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: 'REFUSED',
          details: {'status': 401, 'code': 'SESSION_REVOKED'},
        ),
      );
      await expectLater(
        station.lookupOpening('test-token', scope, intent),
        throwsA(
          isA<OpeningRefused>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.code, 'code', 'SESSION_REVOKED'),
        ),
      );
    },
  );
}
