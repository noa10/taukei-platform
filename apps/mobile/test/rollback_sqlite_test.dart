import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/journal.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, sampleReceipt;

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  for (final conflict in [false, true]) {
    test(
      'cash-confirmed rollback survives SQLite reopen, conflict=$conflict',
      () async {
        final dir = await Directory.systemTemp.createTemp('taukei-rollback-');
        addTearDown(() => dir.delete(recursive: true));
        await databaseFactory.setDatabasesPath(dir.path);
        // Same-transport recovery. Cross-transport holds have a separate suite.
        final raw = File('test/upgrade-1bd4b7f.jsonl')
            .readAsLinesSync()
            .last
            .replaceFirst('http://127.0.0.1:3101', Installation.a.origin);
        final original = RecordSlot.decode(raw);
        expect(original.cashAcknowledged, isTrue);
        final seed = SqliteJournal();
        try {
          await seed.replace(null, original);
        } finally {
          await seed.close();
        }
        final receipt = sampleReceipt();
        final responses = [
          Failure.missing,
          receipt,
          if (conflict)
            sampleReceipt(receiptId: '55555555-5555-4555-8555-555555555555')
          else
            receipt,
          receipt,
        ];
        for (final (index, response) in responses.indexed) {
          final journal = SqliteJournal();
          final api = FakeApi(Installation.a)..lookupResults.add(response);
          final till = Register(api, journal);
          try {
            await till.open();
            await till.signIn('fixture');
            expect(till.canResend, isFalse);
            await till.resend();
            expect(api.posts, isEmpty);
            expect(api.lookups.single.checkoutId, original.attempt.checkoutId);
            expect(api.lookups.single.key, original.attempt.key);
            final stored = (await journal.read())!;
            expect(stored.cashAcknowledged, isTrue);
            expect(stored.receipt, index == 0 ? null : receipt);
            if (index == 0 || (conflict && index >= 2)) {
              expect(till.view, TillView.checking);
              expect(till.receipt, isNull);
            } else {
              expect(till.view, TillView.paid);
              expect(till.receipt, receipt);
              if (index == 1) await till.acknowledgeChange();
              expect(till.changeGiven, isTrue);
            }
          } finally {
            till.dispose();
            await journal.close();
          }
        }
      },
    );
  }
}
