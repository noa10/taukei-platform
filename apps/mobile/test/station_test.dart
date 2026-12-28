import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station.dart';

class _TestRoute extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (uri.host != 'pos.example.org' || uri.scheme != 'https')
        throw StateError('Wrong route');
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
