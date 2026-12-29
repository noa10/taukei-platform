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
