import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';

void main() {
  test('1bd4b7f pending records retain identity or fail closed on transport change', () {
    final rows = File('test/upgrade-1bd4b7f.jsonl').readAsLinesSync();
    expect(rows, hasLength(3));
    if (Installation.a.origin == Installation.a.secureOrigin) {
      for (final row in rows) {
        expect(() => RecordSlot.decode(row), throwsFormatException);
      }
      return;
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
