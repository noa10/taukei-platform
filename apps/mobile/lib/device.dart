import 'dart:io';

import 'package:dio/io.dart';
import 'package:taukei_api_client/taukei_api_client.dart';

import 'checkout.dart';

/// Disposable loopback enrollment only. No platform roots or HTTP fallback.
TaukeiApiClient enrolledClient(Installation site, Directory enrollment) {
  final context = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificates('${enrollment.path}/ca.crt')
    ..useCertificateChain('${enrollment.path}/till.crt')
    ..usePrivateKey('${enrollment.path}/till.key');
  final client = TaukeiApiClient(
    basePathOverride: 'https://127.0.0.1:${site.port}',
  );
  client.dio.options.followRedirects = false;
  client.dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () =>
        HttpClient(context: context)..findProxy = (_) => 'DIRECT',
  );
  return client;
}
