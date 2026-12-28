import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/release_profile.dart';

void main() {
  test(
    'release routing requires explicit installation, DNS authority and mTLS',
    () {
      expect(
        ReleaseProfile.parse(
          'central',
          'pos.example.org',
          'mtls',
        )!.origin.toString(),
        'https://pos.example.org',
      );
      for (final host in [
        '',
        'localhost',
        '127.0.0.1',
        'pos.example.org:80',
        'pos.example.org/path',
        'x@pos.example.org',
        'pos.example.org?x',
      ]) {
        expect(ReleaseProfile.parse('central', host, 'mtls'), isNull);
      }
      for (final site in ['', 'a', 'b', 'synthetic-1']) {
        expect(ReleaseProfile.parse(site, 'pos.example.org', 'mtls'), isNull);
      }
      expect(
        ReleaseProfile.parse('central', 'pos.example.org', 'http'),
        isNull,
      );
    },
  );
}
