import 'dart:convert';
import 'dart:io';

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
          final receipt = await client.practiceReceipt(bearer, rid, 'morning');
          expect(receipt.receiptId, Platform.environment['PRACTICE_RECEIPT']);
          expect(receipt.totalSen, 1300);
          expect(receipt.changeSen, 700);
          await expectLater(
            client.practiceReceipt(bearer, rid, 'other'),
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
                );
              } on HttpException catch (e) {
                expect(e.message, contains('(409)'));
                return null;
              }
            }

            final results = await Future.wait([claim(), claim()]);
            final pair = results.whereType<Map<String, dynamic>>().single;
            await File('$dir/claimed').writeAsString(jsonEncode(pair));
          }
          return;
        }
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
