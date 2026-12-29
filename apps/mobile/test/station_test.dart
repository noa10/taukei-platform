import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station.dart';

class _TestRoute extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (uri.host != 'pos.example.org' || uri.scheme != 'https') {
        throw StateError('Wrong route');
      }
      return SecureSocket.startConnect("127.0.0.1", 14351, context: context);
    };
    return client;
  }
}

void main() {
  const expected = (totalSen: 1300, tenderedSen: 2000);
  TestWidgetsFlutterBinding.ensureInitialized();
  test('hardware channel rejects mixed or missing print attempts', () async {
    const channel = MethodChannel('taukei/station');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final client = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const id = '00000000-0000-4000-8000-000000000001';
    const rid = '00000000-0000-4000-8000-000000000002';
    Object? attempts;
    Object? dispatched;
    Object? quoteResponse;
    Object? receiptResponse;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      if (args['op'] == 'enroll') {
        expect(args['site'], 'central');
        expect(args['host'], 'pos.example.org');
        expect(args['bearer'], 'owner');
        return jsonEncode({'installationId': 'central', 'enrolled': true});
      }
      if (args['op'] == 'quote') return jsonEncode(quoteResponse);
      if (args['op'] == 'receipt') return jsonEncode(receiptResponse);
      expect(args['op'], 'dispatch');
      expect(jsonDecode(utf8.decode(args['body']))['receiptId'], id);
      return jsonEncode(
        dispatched ?? {'installationId': 'central', 'attempts': attempts},
      );
    });
    await client.enroll('owner', 'challenge');
    final quote = {
      'installationId': 'central',
      'requestId': rid,
      'shiftId': 'morning',
      'outletId': 'outlet-central',
      'currency': 'MYR',
      'totalSen': 1300,
      'expiresAt': '2099-01-01T00:00:00.000Z',
    };
    quoteResponse = quote;
    expect(
      await client.quote('clerk', rid, 'morning', [
        {
          'productId': 'rice',
          'quantity': 2,
          'modifiers': ['egg'],
        },
      ]),
      1300,
    );
    for (final bad in [
      {...quote, 'totalSen': -1},
      {...quote, 'totalSen': 2147483648},
      {...quote, 'outletId': 'other'},
      {...quote, 'expiresAt': 123},
      {...quote, 'expiresAt': '2020-01-01T00:00:00.000Z'},
    ]) {
      quoteResponse = bad;
      await expectLater(
        client.quote('clerk', rid, 'morning', const []),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            'Quote unavailable',
          ),
        ),
      );
    }
    for (final bad in [
      null,
      {'receipt': id},
      {'receipt': id, 'kitchen': id},
      {'receipt': rid, 'kitchen': 'invalid'},
    ]) {
      attempts = bad;
      await expectLater(
        client.claimPracticePair('clerk', rid, 'morning', id, expected),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            'Hold unverified print attempts',
          ),
        ),
      );
    }
    Map<String, dynamic> validPair() => {
      'installationId': 'central',
      'attempts': {
        'receipt': '00000000-0000-4000-8000-000000000006',
        'kitchen': '00000000-0000-4000-8000-000000000007',
      },
      'sale': {
        'installationId': 'central',
        'outletId': 'outlet-central',
        'practice': true,
        'status': 'paid',
        'requestId': rid,
        'shiftId': 'morning',
        'receiptId': id,
        'orderId': '00000000-0000-4000-8000-000000000003',
        'saleId': '00000000-0000-4000-8000-000000000004',
        'orderNumber': '45',
        'totalSen': 1300,
        'tenderedSen': 2000,
        'changeSen': 700,
        'lines': [
          {
            'lineNumber': 1,
            'quantity': 2,
            'name': 'Rice',
            'unitPriceSen': 650,
            'lineTotalSen': 1300,
            'modifiers': [
              {'name': 'Egg', 'id': 'egg', 'priceSen': 100},
            ],
          },
        ],
      },
      'ticket': {
        'schemaVersion': 1,
        'type': 'order.updated',
        'eventId': '00000000-0000-4000-8000-000000000005',
        'stage': 'queued',
        'revision': 1,
        'orderId': '00000000-0000-4000-8000-000000000003',
        'orderNumber': '45',
        'items': [
          {
            'quantity': 2,
            'name': 'Rice',
            'modifiers': ['Egg'],
          },
        ],
      },
    };
    dispatched = validPair();
    receiptResponse = validPair()['sale'];
    expect(
      (await client.practiceReceipt(
        'clerk',
        rid,
        'morning',
        expected,
      )).receiptId,
      id,
    );
    receiptResponse = {...validPair()['sale'], 'changeSen': 701};
    await expectLater(
      client.practiceReceipt('clerk', rid, 'morning', expected),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          'Unverified practice receipt',
        ),
      ),
    );
    expect(
      await client.claimPracticePair('clerk', rid, 'morning', id, expected),
      validPair(),
    );
    final mutations = <void Function(Map<String, dynamic>)>[
      (p) => p['attempts']['receipt'] = id,
      (p) => p['sale'].addAll({'tenderedSen': 3000, 'changeSen': 1700}),
      (p) => p['sale']['saleId'] = p['sale']['orderId'],
      (p) => p['ticket']['schemaVersion'] = 2,
      (p) => p['ticket']['items'][0]['quantity'] = 1,
      (p) => p['ticket']['items'][0]['modifiers'] = ['Egg\n'],
      (p) => p['ticket']['items'][0]['extra'] = true,
      (p) => p['sale']['lines'][0]['unitPriceSen'] = 1,
      (p) => p['sale']['lines'][0]['modifiers'][0]['name'] = 'Egg\n',
    ];
    for (final mutate in mutations) {
      final pair = validPair();
      mutate(pair);
      dispatched = pair;
      await expectLater(
        client.claimPracticePair('clerk', rid, 'morning', id, expected),
        throwsA(isA<FormatException>()),
      );
    }
  });
  test('hardware transport failures remain held', () async {
    const channel = MethodChannel('taukei/station');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final client = StationClient.hardware(
      ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, null);
    await expectLater(
      client.enroll('owner', 'challenge'),
      throwsA(isA<HttpException>()),
    );
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'LOCKED', message: 'Station unavailable');
    });
    await expectLater(
      client.enroll('owner', 'challenge'),
      throwsA(
        isA<HttpException>().having(
          (e) => e.message,
          'message',
          'Station unavailable',
        ),
      ),
    );
  });
  final dir = Platform.environment['STATION_FIXTURE'];
  test('staff client replays persisted quote over mutual TLS', () async {
    final context = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates('$dir/ca.crt')
      ..useCertificateChain('$dir/till.crt')
      ..usePrivateKey('$dir/till.key');
    final bearer = File('$dir/h').readAsStringSync().trim().split(' ').last;
    await HttpOverrides.runWithHttpOverrides(() async {
      final client = StationClient(
        ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
        context,
      );
      try {
        final rid = Platform.environment['PRACTICE_REQUEST'];
        if (rid != null) {
          final receipt = await client.practiceReceipt(
            bearer,
            rid,
            'morning',
            expected,
          );
          expect(receipt.receiptId, Platform.environment['PRACTICE_RECEIPT']);
          expect(receipt.totalSen, 1300);
          expect(receipt.changeSen, 700);
          await expectLater(
            client.practiceReceipt(bearer, rid, 'other', expected),
            throwsA(isA<HttpException>()),
          );
          if (Platform.environment['CLAIM_PAIR'] == 'yes') {
            Future<Map<String, dynamic>?> claim() async {
              try {
                return await client.claimPracticePair(
                  bearer,
                  rid,
                  'morning',
                  receipt.receiptId,
                  expected,
                );
              } on HttpException catch (e) {
                expect(e.message, contains('(409)'));
                return null;
              }
            }

            final results = await Future.wait([claim(), claim()]);
            final accepted = results.where((result) => result != null).length;
            expect(accepted, 1, reason: 'Exactly one claim must win');
            final pair = results.firstWhere(
              (result) => result != null,
            ) as Map<String, dynamic>;
            await File('$dir/claimed').writeAsString(jsonEncode(pair));
          }
          return;
        }
        expect(await client.catalog(bearer), [(name: 'Rice', price: 600)]);
        final total = await client.quote(
          bearer,
          '00000000-0000-4000-8000-000000000001',
          'morning',
          [
            {
              'productId': 'rice',
              'quantity': 2,
              'modifiers': ['egg'],
            },
          ],
        );
        expect(total, 1300);
      } finally {
        client.close();
      }
    }, _TestRoute());
  }, skip: dir == null);
}
