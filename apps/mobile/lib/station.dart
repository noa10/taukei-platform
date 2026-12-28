import 'dart:convert';
import 'dart:io';

import 'release_profile.dart';

/// Qualification only. No settlement or automatic retries.
class StationClient {
  final ReleaseProfile profile;
  final HttpClient _http;
  StationClient(this.profile, SecurityContext context)
    : _http = (HttpClient(context: context)
        ..connectionTimeout = const Duration(seconds: 5)
        ..findProxy = ((_) => 'DIRECT'));

  void close() => _http.close(force: true);

  Future<Map<String, dynamic>> _send(
    String bearer,
    String path,
    Map<String, dynamic> data,
  ) async {
    final request = await _http.postUrl(
      profile.origin.resolve('/api/v1/catalog/$path'),
    );
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(data)));
    final response = await request.close().timeout(const Duration(seconds: 8));
    final text = await utf8.decoder
        .bind(response)
        .join()
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200)
      throw HttpException('Station refused request (${response.statusCode})');
    final result = jsonDecode(text);
    if (result is! Map<String, dynamic> ||
        result['installationId'] != profile.installation) {
      throw const FormatException('Wrong installation');
    }
    return result;
  }

  Future<void> enroll(String ownerBearer, String challenge) async {
    final result = await _send(ownerBearer, 'enroll', {'challenge': challenge});
    if (result['enrolled'] != true)
      throw const FormatException('Enrollment unconfirmed');
  }

  Future<int> quote(
    String bearer,
    String requestId,
    String shiftId,
    List<Map<String, dynamic>> items,
  ) async {
    final result = await _send(bearer, 'quote', {
      'requestId': requestId,
      'shiftId': shiftId,
      'items': items,
    });
    final total = result['totalSen'];
    final expiry = DateTime.tryParse(result['expiresAt'] as String? ?? '');
    if (result['requestId'] != requestId ||
        result['shiftId'] != shiftId ||
        result['outletId'] != 'outlet-${profile.installation}' ||
        result['currency'] != 'MYR' ||
        total is! int ||
        total <= 0 ||
        expiry == null ||
        !expiry.isAfter(DateTime.now())) {
      throw const FormatException('Quote unavailable');
    }
    return total;
  }
}
