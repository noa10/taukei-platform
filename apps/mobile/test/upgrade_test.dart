import 'dart:io';

import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, FakeJournal, sampleReceipt;

import 'package:tauke_merchant/journal.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';

void main() {
  test(
    'transport hold survives missing and successful GETs and restart',
    () async {
      final held = RecordSlot(
        Attempt.begin(Installation.a),
        lookupOnly: true,
        cashRecorded: true,
      );
      final journal = FakeJournal(RecordSlot.decode(held.encode()));
      final api = FakeApi(Installation.a)
        ..lookupResults.addAll([Failure.missing, sampleReceipt()]);
      for (var i = 0; i < 2; i++) {
        final register = Register(api, journal);
        await register.open();
        await register.signIn('token');
        expect(register.view, TillView.checking);
        expect(register.canResend, isFalse);
        await register.resend();
        expect(api.posts, isEmpty);
        expect((await journal.read())!.encode(), held.encode());
        register.dispose();
      }
      expect(api.lookups, hasLength(2));
    },
  );
  test('1bd4b7f pending records retain identity or fail closed on transport change', () {
    final rows = File('test/upgrade-1bd4b7f.jsonl').readAsLinesSync();
    expect(rows, hasLength(3));
    if (Installation.a.origin == Installation.a.secureOrigin) {
      for (final row in rows) {
        expect(() => RecordSlot.decode(row), throwsFormatException);
      }
      final upgraded = rows
          .map((row) => decodeForUpgrade(row, Installation.a))
          .toList();
      for (final row in rows) {
        final bytes = decodeForUpgrade(row, Installation.a).encode();
        expect(
          bytes.replaceFirst('"lookupOnly":true,', ''),
          row.replaceFirst('http://', 'https://'),
        );
        expect(RecordSlot.decode(bytes).encode(), bytes);
        for (final bad in [
          row.replaceFirst('3101', '3102'),
          row.replaceFirst('127.0.0.1', 'localhost'),
          '$row ',
          row.replaceFirst(merchant, 'other'),
        ]) {
          expect(
            () => decodeForUpgrade(bad, Installation.a),
            throwsFormatException,
          );
        }
        expect(
          () => decodeForUpgrade(row, Installation.b),
          throwsFormatException,
        );
      }
      expect(upgraded[1].reconcile, isTrue);
      expect(upgraded.last.cashAcknowledged, isTrue);
      return;
    }
    for (final row in rows) {
      final secure = row.replaceFirst('http://', 'https://');
      expect(() => RecordSlot.decode(secure), throwsFormatException);
      expect(
        () => decodeForUpgrade(secure, Installation.a),
        throwsFormatException,
      );
    }
    final records = rows.map(RecordSlot.decode).toList();
    expect(records.map((r) => r.encode()), rows);
    expect(records.map((r) => r.attempt.key).toSet(), hasLength(1));
    expect(records.map((r) => r.attempt.checkoutId).toSet(), hasLength(1));
    expect(records.first.cashAcknowledged, isFalse);
    expect(records[1].reconcile, isTrue);
    expect(records.last.cashAcknowledged, isTrue);
    expect(records.last.receipt, isNull);
  });
}
