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
      for (final site in ['abc', 'a' * 32]) {
        final host = "${'a' * 63}.${'b' * 63}.${'c' * 63}.${'d' * 61}";
        final profile = ReleaseProfile.parse(site, host, 'mtls')!;
        expect(profile.installation, site);
        expect(profile.origin.host, host);
      }
      for (final mode in ['', 'MTLS', 'mtls ', 'https']) {
        expect(
          ReleaseProfile.parse('central', 'pos.example.org', mode),
          isNull,
        );
      }
      for (final host in [
        '',
        'localhost',
        'POS.EXAMPLE.ORG',
        'pos-.example.org',
        '-pos.example.org',
        "${'a' * 64}.example.org",
        "${'a' * 63}.${'b' * 63}.${'c' * 63}.${'d' * 62}",
        '127.0.0.1',
        'pos.example.org:80',
        'pos.example.org/path',
        'x@pos.example.org',
        'pos.example.org?x',
      ]) {
        expect(ReleaseProfile.parse('central', host, 'mtls'), isNull);
      }
      for (final site in ['', 'a', 'b', 'ab', 'synthetic-1', 'a' * 33]) {
        expect(ReleaseProfile.parse(site, 'pos.example.org', 'mtls'), isNull);
      }
      expect(
        ReleaseProfile.parse('central', 'pos.example.org', 'http'),
        isNull,
      );
    },
  );
}
