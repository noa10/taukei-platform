import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

typedef Data = Map<String, dynamic>;

class SessionLost implements Exception {}

class Guest {
  final Uri origin;
  final File file;
  Guest(this.origin, this.file) {
    if (origin.scheme != 'http' ||
        origin.host != '127.0.0.1' ||
        origin.userInfo.isNotEmpty ||
        !origin.hasPort) {
      throw ArgumentError('Local fixture only');
    }
  }

  void save(Data state) {
    final next = File('${file.path}.tmp');
    next.writeAsStringSync(jsonEncode(state), flush: true);
    next.renameSync(file.path);
  }

  Future<Data> run([String? action, bool interrupt = false]) async {
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      Data state;
      if (file.existsSync()) {
        state = jsonDecode(file.readAsStringSync());
        if (state['origin'] != origin.origin) throw SessionLost();
      } else {
        final request = await http.getUrl(origin.resolve('/session'));
        request.followRedirects = false;
        final response = await request.close();
        if (response.statusCode != 200) throw StateError('Session unavailable');
        final cookie = response.cookies.single;
        state = {
          'origin': origin.origin,
          'cookie': '${cookie.name}=${cookie.value}',
          'scope': jsonDecode(await utf8.decoder.bind(response).join()),
        };
        save(state);
      }
      Future<dynamic> call(String path, String method) async {
        final req = await http.openUrl(method, origin.resolve('/pickup$path'));
        req.followRedirects = false;
        req.headers.set('Cookie', state['cookie']);
        req.headers.set('X-Scope', state['scope']);
        if (method == 'POST') {
          req.headers.set('Origin', origin.origin);
          req.headers.set('Idempotency-Key', state['key']);
        }
        final res = await req.close();
        if (method == 'POST' && interrupt) throw StateError('Lost reply');
        if ([401, 403].contains(res.statusCode)) throw SessionLost();
        final body = jsonDecode(await utf8.decoder.bind(res).join());
        if (method == 'POST') {
          if (res.statusCode == 409) return body;
          if (res.statusCode == 404 && body == 'denied') return body;
          if (res.statusCode == 400 && body == 'invalid') return body;
        }
        if (res.statusCode != 200)
          throw StateError('Session or result unavailable');
        return body;
      }

      if (action != null) {
        if (state.containsKey('pending'))
          throw StateError('Pending request requires recovery');
        state['pending'] = action;
        state['key'] = const Uuid().v4();
        save(state);
      }
      String? outcome;
      if (state.containsKey('pending')) {
        outcome = await call(state['pending'], 'POST');
        state.remove('pending');
        state.remove('key');
        save(state);
      }
      final Data data = await call('', 'GET');
      if (outcome != null) data['outcome'] = outcome;
      return data;
    } finally {
      http.close(force: true);
    }
  }
}
