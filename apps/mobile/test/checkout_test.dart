import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:taukei_api_client/taukei_api_client.dart';
import 'package:tauke_merchant/checkout.dart';

const _saleId = '11111111-1111-4111-8111-111111111111';
const _receiptId = '22222222-2222-4222-8222-222222222222';
const _orderId = '33333333-3333-4333-8333-333333333333';

Map<String, dynamic> _receiptMap() => <String, dynamic>{
  'saleId': _saleId,
  'receiptId': _receiptId,
  'orderId': _orderId,
  'orderNumber': '1',
  'businessDate': '2026-12-21',
  'totalSen': total,
  'tenderedSen': tendered,
  'changeSen': tendered - total,
  'status': 'paid',
  'lines': [
    {
      'lineNumber': 1,
      'productId': 'nasi-lemak-ayam',
      'name': 'Nasi Lemak Ayam',
      'quantity': 1,
      'unitPriceSen': total,
      'modifiers': [
        {'id': 'extra-ayam', 'name': 'Extra Ayam', 'priceSen': extraPrice},
      ],
      'lineTotalSen': total,
    },
  ],
};

SaleResponseDto _receiptFrom(Map<String, dynamic> map) =>
    standardSerializers.deserializeWith(SaleResponseDto.serializer, map)
        as SaleResponseDto;

void main() {
  group('Attempt', () {
    test(
      'pins installation, origin, cashier scope, immutable checkout and key',
      () {
        const expectedOrigin =
            String.fromEnvironment('TAUKEI_TRANSPORT') == 'mtls'
            ? 'https://127.0.0.1:3102'
            : 'http://127.0.0.1:3102';
        final attempt = Attempt.begin(Installation.b);
        final decoded = Attempt.decode(attempt.toJson());

        expect(decoded.site, Installation.b);
        expect(decoded.site.origin, expectedOrigin);
        expect(decoded.checkoutId, attempt.checkoutId);
        expect(decoded.key, attempt.key);
        expect(decoded.checkoutId, isNot(decoded.key));
        expect(decoded.body, {
          'checkoutId': attempt.checkoutId,
          'shiftId': 'shift-synthetic-001',
          'items': [
            {
              'productId': 'nasi-lemak-ayam',
              'quantity': 1,
              'modifierIds': ['extra-ayam'],
            },
          ],
          'payment': {'method': 'cash', 'tenderedSen': 2000},
        });
        expect(attempt.toJson(), {
          'v': 1,
          'site': 'b',
          'origin': expectedOrigin,
          'merchant': 'merchant-synthetic',
          'outlet': 'outlet-synthetic',
          'staff': 'staff-cashier-a',
          'checkoutId': attempt.checkoutId,
          'key': attempt.key,
          'body': attempt.body,
        });
      },
    );

    test('rejects tampered request body, version or replayed key', () {
      final base = Attempt.begin(Installation.a).toJson();

      Map<String, dynamic> tampered() =>
          jsonDecode(jsonEncode(base)) as Map<String, dynamic>;

      final body = tampered();
      ((body['body'] as Map<String, dynamic>)['payment']
              as Map<String, dynamic>)['tenderedSen'] =
          3000;
      expect(() => Attempt.decode(body), throwsFormatException);

      final version = tampered()..['v'] = 2;
      expect(() => Attempt.decode(version), throwsFormatException);

      final sameKey = tampered();
      sameKey['checkoutId'] = sameKey['key'];
      expect(() => Attempt.decode(sameKey), throwsFormatException);

      final wrongStaff = tampered()..['staff'] = 'staff-other';
      expect(() => Attempt.decode(wrongStaff), throwsFormatException);
    });
  });

  group('RecordSlot', () {
    test('round-trips pending, manual hold and paid records', () {
      final attempt = Attempt.begin(Installation.a);
      final receipt = _receiptFrom(_receiptMap());

      for (final slot in [
        RecordSlot(attempt),
        RecordSlot(attempt, reconcile: true),
        RecordSlot(attempt, receipt: receipt),
      ]) {
        final decoded = RecordSlot.decode(slot.encode());
        expect(decoded.encode(), slot.encode());
        expect(decoded.attempt.checkoutId, attempt.checkoutId);
        expect(decoded.attempt.key, attempt.key);
        expect(decoded.reconcile, slot.reconcile);
        expect(decoded.receipt?.receiptId, slot.receipt?.receiptId);
      }
    });

    test('rejects non-canonical, damaged, or contradictory stored records', () {
      final attempt = Attempt.begin(Installation.a);
      final receipt = _receiptFrom(_receiptMap());

      final changedBody =
          jsonDecode(RecordSlot(attempt).encode()) as Map<String, dynamic>;
      ((changedBody['attempt'] as Map<String, dynamic>)['body']
              as Map<String, dynamic>)['payment']['tenderedSen'] =
          3000;
      expect(
        () => RecordSlot.decode(jsonEncode(changedBody)),
        throwsFormatException,
      );

      final nonCanonical =
          jsonDecode(RecordSlot(attempt).encode()) as Map<String, dynamic>;
      nonCanonical['reconcile'] = false;
      nonCanonical['extra'] = 'must not be ignored';
      expect(
        () => RecordSlot.decode(jsonEncode(nonCanonical)),
        throwsFormatException,
      );

      final contradiction = jsonDecode(
        RecordSlot(attempt, receipt: receipt).encode(),
      ) as Map<String, dynamic>;
      contradiction['reconcile'] = true;
      expect(
        () => RecordSlot.decode(jsonEncode(contradiction)),
        throwsFormatException,
      );

      final invalidReceipt = jsonDecode(
        RecordSlot(attempt, receipt: receipt).encode(),
      ) as Map<String, dynamic>;
      (invalidReceipt['receipt'] as Map<String, dynamic>)['totalSen'] = 1400;
      expect(
        () => RecordSlot.decode(jsonEncode(invalidReceipt)),
        throwsFormatException,
      );
    });
  });

  group('validateReceipt', () {
    test(
      'accepts the synthetic RM15 receipt with RM20 tender and RM5 change',
      () {
        final receipt = _receiptFrom(_receiptMap());
        expect(() => validateReceipt(receipt), returnsNormally);
        expect(receipt.totalSen, 1500);
        expect(receipt.tenderedSen, 2000);
        expect(receipt.changeSen, 500);
        expect(receipt.lines.single.modifiers.single.priceSen, 300);
      },
    );

    test('rejects any mismatched total, tender, change, order or line', () {
      final valid = _receiptMap();
      final mutations = <String, void Function(Map<String, dynamic>)>{
        'total': (m) => m['totalSen'] = 1400,
        'tendered': (m) => m['tenderedSen'] = 3000,
        'change': (m) => m['changeSen'] = 600,
        'order number': (m) => m['orderNumber'] = '0',
        'order id': (m) => m['orderId'] = 'not-a-uuid',
        'receipt id': (m) => m['receiptId'] = 'not-a-uuid',
        'sale id': (m) => m['saleId'] = 'not-a-uuid',
        'line count': (m) => (m['lines'] as List<dynamic>).add(
          jsonDecode(jsonEncode(m['lines'][0])),
        ),
        'line number': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['lineNumber'] =
                2,
        'quantity': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['quantity'] =
                2,
        'product': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['productId'] =
                'other',
        'unit price': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['unitPriceSen'] =
                1400,
        'line total': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['lineTotalSen'] =
                1400,
        'modifiers': (m) =>
            ((m['lines'] as List<dynamic>)[0]
                    as Map<String, dynamic>)['modifiers'] =
                [],
        'modifier id': (m) =>
            (((m['lines'] as List<dynamic>)[0]
                        as Map<String, dynamic>)['modifiers']
                    as List<dynamic>)[0]['id'] =
                'other',
        'modifier price': (m) =>
            (((m['lines'] as List<dynamic>)[0]
                        as Map<String, dynamic>)['modifiers']
                    as List<dynamic>)[0]['priceSen'] =
                400,
      };

      for (final entry in mutations.entries) {
        final map = jsonDecode(jsonEncode(valid)) as Map<String, dynamic>;
        entry.value(map);
        final SaleResponseDto receipt;
        try {
          receipt = _receiptFrom(map);
        } on Object {
          // Status/type enum decoding may reject some mutations even earlier.
          continue;
        }
        expect(
          () => validateReceipt(receipt),
          throwsFormatException,
          reason: entry.key,
        );
      }

      final badStatus = jsonDecode(jsonEncode(valid)) as Map<String, dynamic>;
      badStatus['status'] = 'pending';
      expect(() => _receiptFrom(badStatus), throwsA(anything));
    });
  });
}
