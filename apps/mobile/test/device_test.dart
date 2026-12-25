import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/device.dart';
import 'package:tauke_merchant/register_api.dart';

void main() {
  test('durable checkout rejects transport changes', () {
    final attempt = Attempt.begin(Installation.a);
    final data = attempt.toJson();
    final secure = const String.fromEnvironment('TAUKEI_TRANSPORT') == 'mtls';
    expect(data['origin'], secure ? 'https://127.0.0.1:3101' : 'http://127.0.0.1:3101');
    data['origin'] = secure ? 'http://127.0.0.1:3101' : 'https://127.0.0.1:3101';
    expect(() => Attempt.decode(data), throwsFormatException);
  });
  test(
    'synthetic TLS requires enrollment and rejects a removed device',
    () async {
      final dir = Directory(Platform.environment['TAUKEI_TLS_TEST_DIR']!);
      final site = Installation.a;
      final serverContext = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(dir.uri.resolve('ca.crt').toFilePath())
        ..useCertificateChain(dir.uri.resolve('server.crt').toFilePath())
        ..usePrivateKey(dir.uri.resolve('server.key').toFilePath());
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        site.port,
        serverContext,
        requestClientCertificate: true,
      );
      addTearDown(() => server.close(force: true));
      bool enrolled = true;
      var calls = 0;
      server.listen((request) async {
        calls++;
        if (!enrolled ||
            request.certificate?.subject.contains('CN=till') != true ||
            request.headers.value('Authorization') != 'Bearer synthetic') {
          request.response.statusCode = 403;
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            '{"installationId":"a","staffId":"staff-cashier-a","merchantId":"merchant-synthetic","outletId":"outlet-synthetic","role":"cashier"}',
          );
        }
        await request.response.close();
      });
      final api = MerchantApi(
        site,
        clientFactory: (_) => enrolledClient(site, dir),
      );
      addTearDown(api.signOut);
      await api.signIn('synthetic');
      enrolled = false;
      await expectLater(api.signIn('synthetic'), throwsA(isA<Failure>()));
      expect(calls, 2);
      final absent = MerchantApi(
        site,
        clientFactory: (_) => enrolledClient(site, Directory('missing')),
      );
      await expectLater(absent.signIn('synthetic'), throwsA(Failure.access));
      expect(calls, 2);
    },
    skip: Platform.environment['TAUKEI_TLS_TEST_DIR'] == null,
  );
}
