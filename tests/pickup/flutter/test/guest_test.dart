import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pickup_lab/guest.dart';

void main() {
  test(
    'guest journal survives lost replies and holds expired sessions',
    () async {
      final dir = await Directory.systemTemp.createTemp('pickup-client-');
      addTearDown(() => dir.delete(recursive: true));
      final journal = File('${dir.path}/guest');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final keys = <String?>[];
      var code = 200;
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/session') {
          response.cookies.add(Cookie('guest', 'fixture'));
          response.write('"scope"');
        } else if (request.method == 'POST') {
          keys.add(request.headers.value('Idempotency-Key'));
          response.statusCode = code;
          response.write(
            {200: '"1"', 409: '"full"', 404: '"denied"', 401: 'expired'}[code],
          );
        } else {
          response.write('{"slots":[],"history":[]}');
        }
        await response.close();
      });
      expect(
        () => Guest(Uri.parse('http://example.invalid:80'), journal),
        throwsArgumentError,
      );
      Future<Data> run([String? path, bool interrupt = false]) =>
          Guest(origin, journal).run(path, interrupt);
      await expectLater(run('/book/A', true), throwsStateError);
      final pending = jsonDecode(journal.readAsStringSync());
      expect(pending['pending'], '/book/A');
      expect(pending['key'], isNotEmpty);
      expect((await run())['outcome'], '1');
      expect(keys, [pending['key'], pending['key']]);
      code = 409;
      expect((await run('/book/B'))['outcome'], 'full');
      code = 404;
      expect((await run('/cancel/99'))['outcome'], 'denied');
      code = 401;
      await expectLater(run('/book/A'), throwsA(isA<SessionLost>()));
      expect(jsonDecode(journal.readAsStringSync())['pending'], '/book/A');
      await expectLater(
        Guest(origin.replace(port: 1), journal).run(),
        throwsA(isA<SessionLost>()),
      );
    },
  );
}
