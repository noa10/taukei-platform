import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/practice_counter.dart';
import 'package:tauke_merchant/opening.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station.dart';

final _profile = ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!;
final _scopeJson = <String, dynamic>{
  'schemaVersion': 1,
  'installationId': 'central',
  'outletId': 'outlet-central',
  'staffId': 'clerk',
  'sessionVersion': 1,
  'deviceFingerprint': List.filled(32, 'AA').join(':'),
  'openingEvidenceEligible': true,
};
final _scope = OpeningScope.parse(_scopeJson, _profile);
const _intent = OpeningIntent(
  intentId: '10000000-0000-4000-8000-000000000001',
  shiftId: 'morning',
  openingSen: 20000,
);

Map<String, dynamic> _expectedRequest(OpeningIntent intent) => {
  ...intent.toJson(),
  'expectedScope': {
    'installationId': 'central',
    'outletId': 'outlet-central',
    'staffId': 'clerk',
    'sessionVersion': 1,
    'deviceFingerprint': List.filled(32, 'AA').join(':'),
  },
};

Map<String, dynamic> _evidence(
  Map<String, dynamic> intent, {
  String status = 'open',
  String decision = 'COMMITTED',
}) => {
  for (final key in [
    'installationId',
    'outletId',
    'staffId',
    'sessionVersion',
    'deviceFingerprint',
  ])
    key: _scopeJson[key],
  // The request-only scope is not part of the authoritative response.
  for (final key in ['intentId', 'shiftId', 'openingSen']) key: intent[key],
  'openedAt': '2027-01-01T00:00:00.000Z',
  'practice': true,
  'decision': decision,
  'status': status,
};

Future<void> _seedOpen(Database journal) async {
  final store = OpeningStore(journal);
  final pending = OpeningRecord.pending(
    profile: _profile,
    scope: _scope,
    intent: _intent,
  );
  expect(await store.reserve(pending), true);
  await store.resolve(
    pending,
    OpeningEvidence.verify(
      _evidence(_intent.toJson()),
      scope: _scope,
      intent: _intent,
    ),
  );
}

Object? _openReply(MethodCall call) {
  final op = call.arguments['op'];
  if (op == 'opening-scope') return jsonEncode(_scopeJson);
  if (op == 'opening-lookup') {
    final body =
        jsonDecode(utf8.decode(call.arguments['body'])) as Map<String, dynamic>;
    expect(body, _expectedRequest(_intent));
    return jsonEncode(_evidence(body));
  }
  return null;
}

Widget _counter(
  StationClient station,
  Database journal, {
  String bearer = 'cashier',
  List<MenuProduct> menu = const [],
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: PracticeCounter(station, bearer, menu, journal: journal),
    ),
  ),
);

Future<void> _startOpening(WidgetTester tester, {String sen = '500'}) async {
  await tester.tap(find.text('Open practice shift'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, 'morning');
  await tester.enterText(find.byType(TextField).last, sen);
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  test('upgrades the journal without losing a pending sale', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    await databaseFactory.setDatabasesPath(dir.path);
    final old = await databaseFactory.openDatabase(
      '${dir.path}/taukei-practice.db',
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) => db.execute(
          'CREATE TABLE pending(slot INTEGER PRIMARY KEY CHECK(slot=1), request TEXT NOT NULL, origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, total INTEGER NOT NULL, tender INTEGER NOT NULL)',
        ),
      ),
    );
    await old.insert('pending', {
      'slot': 1,
      'request': 'original',
      'origin': 'pos.example.org',
      'site': 'central',
      'shift': 'morning',
      'total': 100,
      'tender': 200,
    });
    await old.close();
    final upgraded = await openPracticeJournal();
    addTearDown(upgraded.close);
    expect((await upgraded.query('pending')).single['request'], 'original');
    expect(await upgraded.query('pending_opening'), isEmpty);
    expect(await upgraded.query('opening_intent'), isEmpty);
  });
  test(
    'upgrades a version 2 journal without losing either pending record',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      await databaseFactory.setDatabasesPath(dir.path);
      final old = await databaseFactory.openDatabase(
        '${dir.path}/taukei-practice.db',
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, version) async {
            await db.execute(
              'CREATE TABLE pending(slot INTEGER PRIMARY KEY, request TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE pending_opening(slot INTEGER PRIMARY KEY CHECK(slot=1), origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, opening INTEGER NOT NULL)',
            );
          },
        ),
      );
      await old.insert('pending', {'slot': 1, 'request': 'original'});
      await old.insert('pending_opening', {
        'slot': 1,
        'origin': 'pos.example.org',
        'site': 'central',
        'shift': 'morning',
        'opening': 500,
      });
      await old.close();
      final upgraded = await openPracticeJournal();
      addTearDown(upgraded.close);
      expect((await upgraded.query('pending')).single['request'], 'original');
      final row = (await upgraded.query('pending_opening')).single;
      expect(row['shift'], 'morning');
      expect(row['opening'], 500);
      expect(row['attempt'], '');
      expect(await upgraded.query('opening_intent'), isEmpty);
    },
  );
  test(
    'version 3 migration failure preserves both legacy rows and version',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      await databaseFactory.setDatabasesPath(dir.path);
      final filename = '${dir.path}/taukei-practice.db';
      final original = await databaseFactory.openDatabase(
        filename,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE pending(slot INTEGER PRIMARY KEY,request TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE pending_opening(slot INTEGER PRIMARY KEY,origin TEXT NOT NULL,site TEXT NOT NULL,shift TEXT NOT NULL,opening INTEGER NOT NULL,attempt TEXT NOT NULL)',
            );
            // Fail the additive new-table migration, after the version transaction begins.
            await db.execute(
              'CREATE TABLE opening_intent(incompatible INTEGER)',
            );
          },
        ),
      );
      await original.insert('pending', {'slot': 1, 'request': 'prior-sale'});
      final legacy = {
        'slot': 1,
        'origin': 'pos.example.org',
        'site': 'central',
        'shift': 'legacy',
        'opening': 500,
        'attempt': 'prior-attempt',
      };
      await original.insert('pending_opening', legacy);
      await original.close();
      await expectLater(
        openPracticeJournal(),
        throwsA(isA<DatabaseException>()),
      );
      final reopened = await databaseFactory.openDatabase(
        filename,
        options: OpenDatabaseOptions(version: 3),
      );
      addTearDown(reopened.close);
      expect(await reopened.getVersion(), 3);
      expect((await reopened.query('pending')).single['request'], 'prior-sale');
      expect((await reopened.query('pending_opening')).single, legacy);
    },
  );

  for (final refusal in [401, 403, 409]) {
    testWidgets(
      'first opening refusal $refusal retains exact intent; no status-only release',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final journal = (await tester.runAsync(() async {
          await databaseFactory.setDatabasesPath(dir.path);
          return openPracticeJournal();
        }))!;
        addTearDown(journal.close);
        const channel = MethodChannel('taukei/station');
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          final op = call.arguments['op'] as String;
          calls.add(op);
          if (op == 'opening-scope') return jsonEncode(_scopeJson);
          expect(op, 'opening');
          final exact = (await OpeningStore(journal).read())!;
          expect(exact.isPending, true);
          expect(
            jsonDecode(utf8.decode(call.arguments['body'])),
            _expectedRequest(exact.intent),
          );
          throw PlatformException(
            code: 'REFUSED',
            details: {'status': refusal},
          );
        });
        await tester.pumpWidget(
          _counter(StationClient.hardware(_profile), journal),
        );
        await tester.pumpAndSettle();
        await _startOpening(tester, sen: '0');
        await tester.tap(find.text('Confirm opening'));
        await tester.pumpAndSettle();
        expect(calls, ['opening-scope', 'opening']);
        expect((await OpeningStore(journal).read())!.isPending, true);
        expect(find.text('Check opening'), findsOneWidget);
        expect(find.text('Reconcile opening'), findsNothing);
        expect(find.text('Original opening reference'), findsNothing);
        expect(find.text('Open practice shift'), findsNothing);
        expect(find.textContaining('Verify shift'), findsNothing);
      },
      skip: !practiceEnabled,
    );
  }

  for (final salePending in [false, true]) {
    for (final denial in ['invalid', 'revoked', 'actor', 'device', 'session']) {
      testWidgets(
        'cold ${salePending ? 'sale' : 'opening'} scope $denial conceals local evidence',
        (tester) async {
          final dir = Directory.systemTemp.createTempSync();
          addTearDown(() => dir.deleteSync(recursive: true));
          final journal = (await tester.runAsync(() async {
            await databaseFactory.setDatabasesPath(dir.path);
            return openPracticeJournal();
          }))!;
          addTearDown(journal.close);
          final record = OpeningRecord.pending(
            profile: _profile,
            scope: _scope,
            intent: _intent,
          );
          final store = OpeningStore(journal);
          expect(await store.reserve(record), true);
          if (salePending) {
            await store.resolve(
              record,
              OpeningEvidence.verify(
                _evidence(_intent.toJson()),
                scope: _scope,
                intent: _intent,
              ),
            );
            await journal.insert('pending', {
              'slot': 1,
              'request': '90000000-0000-4000-8000-000000000001',
              'site': 'central',
              'origin': 'pos.example.org',
              'shift': _intent.shiftId,
              'total': 3750,
              'tender': 5000,
            });
          }
          final openingBytes = (await journal.query('opening_intent'))
              .single['record'];
          final saleBytes = await journal.query('pending');
          const channel = MethodChannel('taukei/station');
          final messenger = tester.binding.defaultBinaryMessenger;
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final calls = <String>[];
          messenger.setMockMethodCallHandler(channel, (call) async {
            final op = call.arguments['op'] as String;
            calls.add(op);
            expect(op, 'opening-scope');
            if (denial == 'invalid' || denial == 'revoked') {
              throw PlatformException(
                code: 'REFUSED',
                details: {'status': denial == 'invalid' ? 401 : 403},
              );
            }
            return jsonEncode({
              ..._scopeJson,
              if (denial == 'actor') 'staffId': 'foreign',
              if (denial == 'device')
                'deviceFingerprint': List.filled(32, 'BB').join(':'),
              if (denial == 'session') 'sessionVersion': 2,
            });
          });
          await tester.pumpWidget(
            _counter(
              StationClient.hardware(_profile),
              journal,
              menu: const [
                (
                  category: 'Food',
                  item: (id: 'rice', name: 'Sensitive menu item', price: 500),
                  options: [],
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(calls, ['opening-scope']);
          expect(
            find.textContaining('Manager reconciliation required'),
            findsWidgets,
          );
          for (final hidden in [
            _intent.intentId,
            '90000000-0000-4000-8000-000000000001',
            'Original opening reference',
            'Ticket ID',
            'Reconcile opening',
            'Check receipt',
            'Confirm practice sale',
            'Sensitive menu item',
            'Shift morning',
            'RM 37.50',
            'RM 200.00',
          ]) {
            expect(find.textContaining(hidden), findsNothing, reason: hidden);
          }
          expect(
            (await journal.query('opening_intent')).single['record'],
            openingBytes,
          );
          expect(await journal.query('pending'), saleBytes);
          expect(await journal.query('pending_opening'), isEmpty);
        },
        skip: !practiceEnabled,
      );
    }
  }

  for (final invalidScope in [
    {'sessionVersion': 0},
    {'deviceFingerprint': List.filled(32, 'aa').join(':')},
  ]) {
    testWidgets(
      'old invalid scope ${invalidScope.keys.single} remains opaque and held',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final journal = (await tester.runAsync(() async {
          await databaseFactory.setDatabasesPath(dir.path);
          return openPracticeJournal();
        }))!;
        addTearDown(journal.close);
        final original = OpeningRecord.pending(
          profile: _profile,
          scope: _scope,
          intent: _intent,
        );
        final raw = jsonEncode({
          ...jsonDecode(original.encode()) as Map<String, dynamic>,
          'scope': {..._scopeJson, ...invalidScope},
        });
        await journal.insert('opening_intent', {'slot': 1, 'record': raw});
        const channel = MethodChannel('taukei/station');
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.arguments['op'] as String);
          return jsonEncode(_scopeJson);
        });
        await tester.pumpWidget(
          _counter(StationClient.hardware(_profile), journal),
        );
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        expect(find.textContaining('Contact your manager'), findsOneWidget);
        for (final hidden in [
          _intent.intentId,
          'Original opening reference',
          'Reconcile opening',
          'Open practice shift',
          'Verify shift',
        ]) {
          expect(find.textContaining(hidden), findsNothing);
        }
        expect((await journal.query('opening_intent')).single['record'], raw);
      },
      skip: !practiceEnabled,
    );
  }

  testWidgets(
    'unauthenticated legacy pending sale is a generic hold without receipt or menu exposure',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final journal = (await tester.runAsync(() async {
        await databaseFactory.setDatabasesPath(dir.path);
        return openPracticeJournal();
      }))!;
      addTearDown(journal.close);
      final original = {
        'slot': 1,
        'request': '90000000-0000-4000-8000-000000000002',
        'site': 'central',
        'origin': 'pos.example.org',
        'shift': 'legacy-secret',
        'total': 3750,
        'tender': 5000,
      };
      await journal.insert('pending', original);
      const channel = MethodChannel('taukei/station');
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.arguments['op'] as String);
        throw PlatformException(code: 'LOCKED');
      });
      await tester.pumpWidget(
        _counter(StationClient.hardware(_profile), journal),
      );
      await tester.pumpAndSettle();
      expect(calls, ['catalog']);
      expect(
        find.textContaining('Manager reconciliation required'),
        findsWidgets,
      );
      expect(find.textContaining('legacy-secret'), findsNothing);
      expect(find.textContaining(original['request'] as String), findsNothing);
      expect(find.textContaining('RM 37.50'), findsNothing);
      expect(find.text('Ticket ID'), findsNothing);
      expect(find.text('Check receipt'), findsNothing);
      expect((await journal.query('pending')).single, original);
    },
    skip: !practiceEnabled,
  );

  testWidgets('scope revocation between quote and pay blocks new writes', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = (await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    }))!;
    addTearDown(journal.close);
    await _seedOpen(journal);
    const channel = MethodChannel('taukei/station');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var revoked = false;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final op = call.arguments['op'] as String;
      calls.add(op);
      if (op == 'opening-scope' && revoked) {
        throw PlatformException(
          code: 'REFUSED',
          details: {'status': 401, 'code': 'SESSION_REVOKED'},
        );
      }
      final reply = _openReply(call);
      if (reply != null) return reply;
      expect(op, 'quote');
      final body = jsonDecode(utf8.decode(call.arguments['body']));
      return jsonEncode({
        'installationId': 'central',
        'outletId': 'outlet-central',
        'requestId': body['requestId'],
        'shiftId': 'morning',
        'totalSen': 500,
        'currency': 'MYR',
        'expiresAt': '2099-01-01T00:00:00Z',
        'items': [
          {
            'id': 'rice',
            'name': 'Rice',
            'quantity': 1,
            'priceSen': 500,
            'lineSen': 500,
            'modifiers': [],
          },
        ],
      });
    });
    await tester.pumpWidget(
      _counter(
        StationClient.hardware(_profile),
        journal,
        menu: const [
          (
            category: 'Food',
            item: (id: 'rice', name: 'Rice', price: 500),
            options: [],
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add Rice'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.textContaining('Verify shift'));
    await tester.tap(find.textContaining('Verify shift'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Exact'));
    await tester.tap(find.text('Exact'));
    await tester.pumpAndSettle();
    revoked = true;
    await tester.ensureVisible(find.text('Confirm practice sale'));
    await tester.tap(find.text('Confirm practice sale'));
    await tester.pumpAndSettle();
    expect(calls.where((op) => op == 'practice'), isEmpty);
    expect(await journal.query('pending'), isEmpty);
    expect((await OpeningStore(journal).read())!.enablesCheckout, true);
    expect(find.text('Check opening'), findsOneWidget);
    expect(find.textContaining('Verify shift'), findsNothing);
    expect(find.text('Confirm practice sale'), findsNothing);
  }, skip: !practiceEnabled);

  testWidgets('opening accepts zero and rejects mismatched confirmations', (
    tester,
  ) async {
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    const channel = MethodChannel('taukei/station');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const valid = {
      'installationId': 'central',
      'outletId': 'outlet-central',
      'shiftId': 'morning',
      'openingSen': 0,
      'practice': true,
      'status': 'open',
    };
    var response = valid;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => jsonEncode(response),
    );
    await station.openPractice('cashier', 'morning', 0);
    for (final mismatch in [
      {'installationId': 'elsewhere'},
      {'outletId': 'other'},
      {'shiftId': 'wrong'},
      {'openingSen': 1},
      {'openingSen': 0.0},
      {'practice': false},
      {'status': 'closed'},
    ]) {
      response = {...valid, ...mismatch};
      await expectLater(
        station.openPractice('cashier', 'morning', 0),
        throwsFormatException,
      );
    }
  }, skip: !practiceEnabled);
  testWidgets('production station refuses practice opening without transport', (
    tester,
  ) async {
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    const channel = MethodChannel('taukei/station');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return jsonEncode({});
    });
    await expectLater(
      station.openPractice('cashier', 'morning', 0),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Practice disabled',
        ),
      ),
    );
    expect(calls, 0);
  }, skip: practiceEnabled);
  testWidgets(
    'opening lost reply persists binding; only read-only exact recovery enables checkout',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      var journal = (await tester.runAsync(() async {
        await databaseFactory.setDatabasesPath(dir.path);
        return openPracticeJournal();
      }))!;
      addTearDown(() => journal.close());
      final station = StationClient.hardware(_profile);
      const channel = MethodChannel('taukei/station');
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = <String>[];
      Map<String, dynamic>? submitted;
      String? submittedBytes;
      var scope = _scopeJson;
      var lookup = '409';
      messenger.setMockMethodCallHandler(channel, (call) async {
        final op = call.arguments['op'] as String;
        calls.add(op);
        final wire = utf8.decode(call.arguments['body']);
        final body = jsonDecode(wire) as Map<String, dynamic>;
        if (op == 'opening-scope') return jsonEncode(scope);
        if (op == 'opening') {
          submitted = body;
          submittedBytes = wire;
          final row = (await OpeningStore(journal).read())!;
          expect(row.isPending, true);
          expect(submitted, _expectedRequest(row.intent));
          expect(call.arguments['expectedFingerprint'], row.scope.deviceFingerprint);
          expect(row.scope.sameBinding(_scope), true);
          expect(row.encode(), isNot(contains('cashier')));
          throw PlatformException(code: 'LOST');
        }
        if (op == 'opening-lookup') {
          expect(wire, submittedBytes);
          expect(body, submitted);
          expect(call.arguments['expectedFingerprint'], _scope.deviceFingerprint);
          if (lookup != 'open') {
            throw PlatformException(
              code: 'REFUSED',
              details: {
                'status': int.parse(lookup),
                'code': 'REQUEST_INCOMPLETE',
              },
            );
          }
          return jsonEncode(_evidence(body));
        }
        expect(op, 'catalog');
        return jsonEncode({
          'installationId': 'central',
          'outletId': 'outlet-central',
          'products': [],
        });
      });
      await tester.pumpWidget(_counter(station, journal));
      await tester.pumpAndSettle();
      expect(find.textContaining('Verify shift'), findsNothing);
      await _startOpening(tester, sen: '99999999');
      for (final bad in ['-1', '1.5', '100000000']) {
        await tester.enterText(find.byType(TextField).last, bad);
        await tester.tap(find.text('Confirm opening'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Enter whole sen'), findsOneWidget);
      }
      expect(calls, isEmpty);
      await tester.enterText(find.byType(TextField).last, '99999999');
      await tester.tap(find.text('Confirm opening'));
      await tester.pumpAndSettle();
      expect(calls, ['opening-scope', 'opening']);
      final retained = (await OpeningStore(journal).read())!.encode();
      expect(find.text('Check opening'), findsOneWidget);
      expect(find.textContaining('Verify shift'), findsNothing);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.runAsync(() async {
        await journal.close();
        journal = await openPracticeJournal();
      });
      await tester.pumpWidget(
        _counter(
          StationClient.hardware(
            ReleaseProfile.parse('other', 'other.example.org', 'mtls')!,
          ),
          journal,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Manager reconciliation required'),
        findsOneWidget,
      );
      expect(calls.length, 2);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      scope = {..._scopeJson, 'sessionVersion': 2};
      await tester.pumpWidget(
        _counter(station, journal, bearer: 'new-session'),
      );
      await tester.pumpAndSettle();
      expect(calls.last, 'opening-scope');
      expect(calls, ['opening-scope', 'opening', 'opening-scope']);
      expect(find.text('Original opening reference'), findsNothing);
      expect(find.text('Reconcile opening'), findsNothing);
      expect(
        find.textContaining('Manager reconciliation required'),
        findsOneWidget,
      );
      expect((await OpeningStore(journal).read())!.encode(), retained);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      scope = _scopeJson;
      await tester.pumpWidget(_counter(station, journal));
      await tester.pumpAndSettle();
      expect(calls.last, 'opening-lookup');
      expect(find.textContaining('remains unconfirmed'), findsOneWidget);
      lookup = '403';
      await tester.tap(find.text('Check opening'));
      await tester.pumpAndSettle();
      expect((await OpeningStore(journal).read())!.encode(), retained);
      expect(find.text('Original opening reference'), findsNothing);
      expect(find.text('Reconcile opening'), findsNothing);
      expect(find.textContaining('Verify shift'), findsNothing);
      lookup = 'open';
      await tester.tap(find.text('Check opening'));
      await tester.pumpAndSettle();
      expect((await OpeningStore(journal).read())!.enablesCheckout, true);
      expect(calls.where((op) => op == 'opening').length, 1);
      expect(calls.where((op) => op == 'opening-reconcile'), isEmpty);
      expect(find.textContaining('Verify shift'), findsOneWidget);
    },
    skip: !practiceEnabled,
  );

  for (final decision in ['COMMITTED', 'FENCED_NO_OPENING']) {
    testWidgets(
      'cold historical $decision is terminal; delayed open cannot overwrite it',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final journal = (await tester.runAsync(() async {
          await databaseFactory.setDatabasesPath(dir.path);
          return openPracticeJournal();
        }))!;
        addTearDown(journal.close);
        final station = StationClient.hardware(_profile);
        const channel = MethodChannel('taukei/station');
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final pendingReply = Completer<String>();
        final calls = <String>[];
        Map<String, dynamic>? intent;
        messenger.setMockMethodCallHandler(channel, (call) async {
          final op = call.arguments['op'] as String;
          calls.add(op);
          if (op == 'opening-scope') return jsonEncode(_scopeJson);
          final body = jsonDecode(
            utf8.decode(call.arguments['body']),
          ) as Map<String, dynamic>;
          if (op == 'opening') {
            intent = body;
            final row = (await OpeningStore(journal).read())!;
            expect(body, _expectedRequest(row.intent));
            return pendingReply.future;
          }
          expect(op, 'opening-lookup');
          expect(body, intent);
          return jsonEncode(
            _evidence(
              body,
              decision: decision,
              status: decision == 'COMMITTED' ? 'closed' : decision,
            ),
          );
        });
        await tester.pumpWidget(_counter(station, journal));
        await tester.pumpAndSettle();
        await _startOpening(tester);
        await tester.tap(find.text('Confirm opening'));
        await tester.pump();
        expect(calls, ['opening-scope', 'opening']);
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        await tester.pumpWidget(_counter(station, journal));
        await tester.pumpAndSettle();
        final terminal = (await OpeningStore(journal).read())!;
        expect(terminal.isResolved, true);
        expect(terminal.enablesCheckout, false);
        pendingReply.complete(jsonEncode(_evidence(intent!)));
        await tester.pumpAndSettle();
        expect(
          (await OpeningStore(journal).read())!.encode(),
          terminal.encode(),
        );
        expect(find.textContaining('Verify shift'), findsNothing);
        expect(find.text('Start another practice shift'), findsOneWidget);
        expect(calls, [
          'opening-scope',
          'opening',
          'opening-scope',
          'opening-lookup',
        ]);
      },
      skip: !practiceEnabled,
    );
  }

  testWidgets('explicit reconciliation only fences the exact held intent', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = (await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    }))!;
    addTearDown(journal.close);
    final store = OpeningStore(journal);
    final retained = OpeningRecord.pending(
      profile: _profile,
      scope: _scope,
      intent: _intent,
    );
    expect(await store.reserve(retained), true);
    const channel = MethodChannel('taukei/station');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final calls = <String>[];
    var forbidden = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final op = call.arguments['op'] as String;
      calls.add(op);
      if (op == 'opening-scope') return jsonEncode(_scopeJson);
      final body = jsonDecode(
        utf8.decode(call.arguments['body']),
      ) as Map<String, dynamic>;
      expect(body, _expectedRequest(_intent));
      expect(call.arguments['expectedFingerprint'], retained.scope.deviceFingerprint);
      if (op == 'opening-lookup') {
        throw PlatformException(code: 'REFUSED', details: 409);
      }
      expect(op, 'opening-reconcile');
      if (forbidden) {
        throw PlatformException(
          code: 'REFUSED',
          details: {'status': 403, 'code': 'STAFF_FORBIDDEN'},
        );
      }
      return jsonEncode(
        _evidence(
          body,
          decision: 'FENCED_NO_OPENING',
          status: 'FENCED_NO_OPENING',
        ),
      );
    });
    await tester.pumpWidget(
      _counter(StationClient.hardware(_profile), journal),
    );
    await tester.pumpAndSettle();
    expect(calls, ['opening-scope', 'opening-lookup']);
    await tester.tap(find.text('Reconcile opening'));
    await tester.pumpAndSettle();
    expect(calls.length, 2);
    await tester.tap(find.text('Confirm opening reconciliation'));
    await tester.pumpAndSettle();
    expect(calls, [
      'opening-scope',
      'opening-lookup',
      'opening-scope',
      'opening-reconcile',
    ]);
    expect((await store.read())!.encode(), retained.encode());
    expect(find.text('Original opening reference'), findsNothing);
    expect(find.text('Reconcile opening'), findsNothing);
    expect(find.textContaining('Verify shift'), findsNothing);
    forbidden = false;
    await tester.tap(find.text('Check opening'));
    await tester.pumpAndSettle();
    expect(calls.sublist(4), ['opening-scope', 'opening-lookup']);
    await tester.tap(find.text('Reconcile opening'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm opening reconciliation'));
    await tester.pumpAndSettle();
    expect(calls, [
      'opening-scope',
      'opening-lookup',
      'opening-scope',
      'opening-reconcile',
      'opening-scope',
      'opening-lookup',
      'opening-scope',
      'opening-reconcile',
    ]);
    expect((await store.read())!.decision, 'FENCED_NO_OPENING');
    expect(find.textContaining('Verify shift'), findsNothing);
  }, skip: !practiceEnabled);

  testWidgets('legacy pending sale and opening recover in order', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    await journal!.insert('pending', {
      'slot': 1,
      'request': '00000000-0000-4000-8000-000000000001',
      'site': 'central',
      'origin': 'pos.example.org',
      'shift': 'morning',
      'total': 100,
      'tender': 200,
    });
    await journal.insert('pending_opening', {
      'slot': 1,
      'site': 'central',
      'origin': 'pos.example.org',
      'shift': 'morning',
      'opening': 500,
      'attempt': 'old',
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('taukei/station');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments['op'] == 'catalog') {
        return jsonEncode({
          'installationId': 'central',
          'outletId': 'outlet-central',
          'products': [],
        });
      }
      expect(call.arguments['op'], 'receipt');
      return jsonEncode({
        'installationId': 'central',
        'outletId': 'outlet-central',
        'requestId': '00000000-0000-4000-8000-000000000001',
        'shiftId': 'morning',
        'totalSen': 100,
        'tenderedSen': 200,
        'changeSen': 100,
        'receiptId': '00000000-0000-4000-8000-000000000002',
        'status': 'paid',
        'practice': true,
      });
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PracticeCounter(
              StationClient.hardware(
                ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
              ),
              'cashier',
              const [],
              journal: journal,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Check receipt'), findsOneWidget);
    expect(find.text('Ticket ID'), findsNothing);
    expect(find.text('Shift morning · RM 1.00'), findsNothing);
    await tester.tap(find.text('Check receipt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next ticket'));
    await tester.pumpAndSettle();
    expect(await journal.query('pending'), isEmpty);
    expect(
      find.textContaining('Legacy opening has no verified'),
      findsOneWidget,
    );
    expect(find.text('Check opening'), findsNothing);
    expect((await journal.query('pending_opening')).single['opening'], 500);
    expect(await journal.query('opening_intent'), isEmpty);
  }, skip: !practiceEnabled);

  testWidgets('stale counter cannot reserve an opening over a pending sale', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('taukei/station');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      throw PlatformException(code: 'lost');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PracticeCounter(
              StationClient.hardware(
                ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
              ),
              'cashier',
              const [],
              journal: journal,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _startOpening(tester);
    await journal!.insert('pending', {
      'slot': 1,
      'request': 'existing',
      'site': 'central',
      'origin': 'pos.example.org',
      'shift': 'morning',
      'total': 100,
      'tender': 200,
    });
    await tester.tap(find.text('Confirm opening'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(await journal.query('pending_opening'), isEmpty);
    expect(find.text('Confirm opening'), findsNothing);
    expect(find.textContaining('Verify shift'), findsNothing);
  }, skip: !practiceEnabled);

  testWidgets('two stale counters cannot both start openings', (tester) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('taukei/station');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final response = Completer<String>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments['op'] == 'opening-scope') {
        return jsonEncode(_scopeJson);
      }
      expect(call.arguments['op'], 'opening');
      calls++;
      return response.future;
    });
    const first = ValueKey('first');
    const second = ValueKey('second');
    Finder within(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: PracticeCounter(
                    station,
                    'cashier',
                    const [],
                    key: first,
                    journal: journal,
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: PracticeCounter(
                    station,
                    'cashier',
                    const [],
                    key: second,
                    journal: journal,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in [first, second]) {
      await tester.tap(within(key, find.text('Open practice shift')));
      await tester.pumpAndSettle();
      await tester.enterText(
        within(key, find.byType(TextField)).first,
        'morning',
      );
      await tester.enterText(within(key, find.byType(TextField)).last, '500');
    }
    await tester.tap(within(first, find.text('Confirm opening')));
    await tester.pump();
    expect(calls, 1);
    await tester.tap(within(second, find.text('Confirm opening')));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(
      within(second, find.textContaining('Journal changed')),
      findsOneWidget,
    );
    expect(within(second, find.textContaining('Verify shift')), findsNothing);
    expect((await journal!.query('opening_intent')).length, 1);
    response.completeError(PlatformException(code: 'lost'));
    await tester.pumpAndSettle();
  }, skip: !practiceEnabled);

  testWidgets('stale sale cannot reserve over an opening', (tester) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    await _seedOpen(journal!);
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('taukei/station');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final opening = _openReply(call);
      if (opening != null) return opening;
      final op = call.arguments['op'] as String;
      calls.add(op);
      final body = jsonDecode(utf8.decode(call.arguments['body']));
      return jsonEncode({
        'installationId': 'central',
        'outletId': 'outlet-central',
        'requestId': body['requestId'],
        'shiftId': 'morning',
        'totalSen': 500,
        'items': [
          {
            'id': 'rice',
            'name': 'Rice',
            'quantity': 1,
            'priceSen': 500,
            'lineSen': 500,
            'modifiers': [],
          },
        ],
        'currency': 'MYR',
        'expiresAt': '2099-01-01T00:00:00Z',
      });
    });
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PracticeCounter(station, 'cashier', const [
              (
                category: 'Food',
                item: (id: 'rice', name: 'Rice', price: 500),
                options: [],
              ),
            ], journal: journal),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add Rice'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.textContaining('Verify shift'));
    await tester.tap(find.textContaining('Verify shift'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Exact'));
    await tester.tap(find.text('Exact'));
    await tester.pumpAndSettle();
    await journal.insert('pending_opening', {
      'slot': 1,
      'site': 'central',
      'origin': 'pos.example.org',
      'shift': 'morning',
      'opening': 500,
      'attempt': 'other',
    });
    await tester.ensureVisible(find.text('Confirm practice sale'));
    await tester.tap(find.text('Confirm practice sale'));
    await tester.pumpAndSettle();
    expect(calls, ['quote']);
    expect(await journal.query('pending'), isEmpty);
    expect(find.text('Confirm practice sale'), findsNothing);
    expect(find.textContaining('Journal changed'), findsOneWidget);
  }, skip: !practiceEnabled);

  testWidgets('category selection preserves separate variants and edits', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    await _seedOpen(journal!);
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    const channel = MethodChannel('taukei/station');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const site = {'installationId': 'central', 'outletId': 'outlet-central'};
    Object? cart;
    var offset = 1;
    var expiry = '2099-01-01T00:00:00Z';
    messenger.setMockMethodCallHandler(channel, (call) async {
      final opening = _openReply(call);
      if (opening != null) return opening;
      if (call.arguments['op'] == 'catalog') {
        return jsonEncode({
          ...site,
          'products': [
            {
              'id': 'rice',
              'name': 'Rice',
              'priceSen': 501,
              'category': 'Food',
              'modifiers': [
                {'id': 'egg', 'name': 'Egg', 'priceSen': 153},
              ],
            },
            {
              'id': 'tea',
              'name': 'Tea',
              'priceSen': 200,
              'category': 'Drinks',
              'modifiers': [],
            },
          ],
        });
      }
      expect(call.arguments['op'], 'quote');
      final body = jsonDecode(utf8.decode(call.arguments['body']));
      cart = body['items'];
      return jsonEncode({
        ...site,
        'requestId': body['requestId'],
        'shiftId': 'morning',
        'totalSen': 1155,
        'items': [
          {
            'id': 'rice',
            'name': 'Rice',
            'quantity': 1,
            'priceSen': 501 + offset,
            'lineSen': 654 - offset,
            'modifiers': [
              {'id': 'egg', 'name': 'Egg', 'priceSen': 153 - 2 * offset},
            ],
          },
          {
            'id': 'rice',
            'name': 'Rice',
            'quantity': 1,
            'priceSen': 501 + offset,
            'lineSen': 501 + offset,
            'modifiers': [],
          },
        ],
        'currency': 'MYR',
        'expiresAt': expiry,
      });
    });
    final menu = await station.menu('cashier');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PracticeCounter(
              station,
              'cashier',
              menu,
              now: tester.binding.clock.now,
              journal: journal,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Food'));
    expect(find.text('Tea'), findsNothing);
    await tap(find.byTooltip('Add Rice'));
    await tap(find.textContaining('Egg'));
    await tap(find.text('New line'));
    await tap(find.text('Drinks'));
    await tap(find.textContaining('Verify shift and total · RM 11.55'));
    expect(find.textContaining('Prices changed'), findsOneWidget);
    expect(find.text('Confirm practice sale'), findsNothing);
    offset = 0;
    expiry = tester.binding.clock
        .now()
        .toUtc()
        .add(const Duration(minutes: 5))
        .toIso8601String();
    await tap(find.textContaining('Verify shift'));
    await tap(find.text('Exact'));
    await tester.pump(const Duration(minutes: 5));
    await tap(find.text('Confirm practice sale'));
    expect(await journal.query('pending'), isEmpty);
    expect(find.textContaining('Quote expired'), findsOneWidget);
    expiry = '2099-01-01T00:00:00Z';
    await tap(find.textContaining('Verify shift'));
    expect(cart, [
      {
        'productId': 'rice',
        'quantity': 1,
        'modifiers': ['egg'],
      },
      {'productId': 'rice', 'quantity': 1, 'modifiers': []},
    ]);
    expect(find.text('1 × Rice'), findsNWidgets(2));
    await tap(find.text('Edit ticket'));
    await tap(find.text('Food'));
    await tap(find.byTooltip('Remove Rice').first);
    expect(
      find.textContaining('Verify shift and total · RM 5.01'),
      findsOneWidget,
    );
    expect(find.text('Refresh availability'), findsNothing);
    await tap(find.text('Clear ticket'));
    expect(find.textContaining('Ticket cleared'), findsOneWidget);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => _openReply(call) ?? jsonEncode({...site, 'products': []}),
    );
    expect(find.text('Refresh availability'), findsOneWidget);
    await tap(find.text('Refresh availability'));
    expect(find.text('No items available'), findsOneWidget);
  }, skip: !practiceEnabled);
  testWidgets('lost reply survives reopening and never resubmits', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    });
    addTearDown(() => journal!.close());
    await _seedOpen(journal!);
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    final calls = <String>[];
    String? id;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('taukei/station'),
      (call) async {
        final opening = _openReply(call);
        if (opening != null) return opening;
        final op = call.arguments['op'] as String;
        calls.add(op);
        final body = jsonDecode(utf8.decode(call.arguments['body']));
        id ??= body['requestId'];
        expect(body['requestId'], id);
        expect(body['shiftId'], 'morning');
        final base = {
          'installationId': 'central',
          'outletId': 'outlet-central',
          'requestId': id,
          'shiftId': 'morning',
          'totalSen': 1300,
        };
        if (op == 'quote') {
          expect(body['items'], [
            {
              'productId': 'rice',
              'quantity': 2,
              'modifiers': ['egg'],
            },
          ]);
          return jsonEncode({
            ...base,
            'items': [
              {
                'id': 'rice',
                'name': 'Rice',
                'quantity': 2,
                'priceSen': 500,
                'lineSen': 1300,
                'modifiers': [
                  {'id': 'egg', 'name': 'Egg', 'priceSen': 150},
                ],
              },
            ],
            'currency': 'MYR',
            'expiresAt': '2099-01-01T00:00:00Z',
          });
        }
        if (op == 'practice') {
          expect(body['tenderedSen'], 2000);
          throw PlatformException(code: 'LOST');
        }
        if (op == 'reconcile') {
          return jsonEncode({...base, 'practice': true, 'status': 'abandoned'});
        }
        expect(op, 'receipt');
        return jsonEncode({
          ...base,
          'status': 'paid',
          'practice': true,
          'tenderedSen': 2000,
          'changeSen': 700,
          'receiptId': '00000000-0000-4000-8000-000000000001',
        });
      },
    );
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PracticeCounter(station, 'cashier', const [
                (
                  category: 'Food',
                  item: (id: 'rice', name: 'Rice', price: 500),
                  options: [(id: 'egg', name: 'Egg', price: 150)],
                ),
              ], journal: journal),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await open();
    await tap(find.byTooltip('Add Rice'));
    await tap(find.byTooltip('Add Rice'));
    await tap(find.textContaining('Egg'));
    await tap(find.textContaining('Verify shift'));
    expect(find.text('+ Egg · RM 1.50 each'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '10.00');
    await tester.pump();
    expect(find.text('Still due'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Confirm practice sale'),
          )
          .onPressed,
      isNull,
    );
    await tap(find.text('Exact'));
    expect(find.text('RM 0.00'), findsOneWidget);
    await tap(find.text('RM 20.00'));
    expect(find.text('RM 7.00'), findsOneWidget);
    await tester.pump();
    await tap(find.text('Confirm practice sale'));
    expect(find.text('Check receipt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await open();
    await tap(find.text('Check receipt'));
    expect(find.text('Paid · Change RM 7.00'), findsOneWidget);
    expect(find.bySemanticsLabel('Paid · Change RM 7.00'), findsOneWidget);
    await tap(find.text('Next ticket'));
    expect(find.text('Rice'), findsOneWidget);
    expect(calls, ['quote', 'practice', 'receipt']);
    await tester.pumpWidget(const SizedBox());
    id = '00000000-0000-4000-8000-000000000008';
    await journal.insert('pending', {
      'slot': 1,
      'request': id,
      'site': 'central',
      'origin': 'pos.example.org',
      'shift': 'morning',
      'total': 1300,
      'tender': 2000,
    });
    await open();
    await tap(find.text('Close if unpaid'));
    expect(calls.length, 3);
    await tap(find.text('Confirm closure'));
    expect(find.textContaining('Unpaid ticket closed'), findsOneWidget);
    expect(calls, ['quote', 'practice', 'receipt', 'reconcile']);
    await tap(find.text('Next ticket'));
    expect(await journal.query('pending'), isEmpty);
  }, skip: !practiceEnabled);
}
