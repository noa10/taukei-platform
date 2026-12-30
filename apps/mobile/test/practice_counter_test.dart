import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/practice_counter.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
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
    'opening requires opt-in and retries the same authenticated float',
    (tester) async {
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
      const channel = MethodChannel('taukei/station');
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const site = {'installationId': 'central', 'outletId': 'outlet-central'};
      final requests = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments['op'], 'open');
        expect(call.arguments['bearer'], 'cashier');
        requests.add(jsonDecode(utf8.decode(call.arguments['body'])));
        if (requests.length == 1) throw PlatformException(code: 'lost');
        return jsonEncode({
          ...site,
          'shiftId': 'morning',
          'openingSen': 99999999,
          'practice': true,
          'status': 'open',
        });
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PracticeCounter(
                station,
                'cashier',
                const [],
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

      await tester.enterText(find.byType(TextField), 'morning');
      await tap(find.text('Open practice shift'));
      for (final bad in ['-1', '1.5', '100000000']) {
        await tester.enterText(find.byType(TextField).last, bad);
        await tap(find.text('Confirm opening'));
        expect(find.textContaining('Enter whole sen'), findsOneWidget);
      }
      expect(requests, isEmpty);
      await tester.enterText(find.byType(TextField).last, '99999999');
      await tap(find.text('Confirm opening'));
      expect(requests, hasLength(1));
      await tap(find.text('Retry opening'));
      const expected = {'shiftId': 'morning', 'openingSen': 99999999};
      expect(requests, [expected, expected]);
      expect(
        find.textContaining('Practice shift morning open'),
        findsOneWidget,
      );
    },
    skip: !practiceEnabled,
  );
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

    await tester.enterText(find.byType(TextField), 'morning');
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
    expect(await journal!.query('pending'), isEmpty);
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
    await tap(find.byTooltip('Remove Rice'));
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => jsonEncode({...site, 'products': []}),
    );
    expect(find.text('Refresh availability'), findsOneWidget);
    await tap(find.text('Refresh availability'));
    expect(find.text('No items available'), findsOneWidget);
  });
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
    final station = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    final calls = <String>[];
    String? id;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('taukei/station'),
      (call) async {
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
    await tester.enterText(find.byType(TextField), 'morning');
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
    await journal!.insert('pending', {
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
