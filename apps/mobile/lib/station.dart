import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'release_profile.dart';

/// Qualification only. No settlement or automatic retries.
class StationClient {
  final ReleaseProfile profile;
  final HttpClient? _http;
  StationClient.hardware(this.profile) : _http = null;
  StationClient(this.profile, SecurityContext context)
    : _http = (HttpClient(context: context)
        ..connectionTimeout = const Duration(seconds: 5)
        ..findProxy = ((_) => 'DIRECT'));

  void close() => _http?.close(force: true);

  Future<Map<String, dynamic>> _send(
    String bearer,
    String path,
    Map<String, dynamic> data,
  ) async {
    final client = _http;
    final String text;
    if (client == null) {
      final response = await const MethodChannel('taukei/station')
          .invokeMethod<String>('post', {
            'site': profile.installation,
            'host': profile.origin.host,
            'op': path,
            'bearer': bearer,
            'body': utf8.encode(jsonEncode(data)),
          })
          .timeout(const Duration(seconds: 16));
      if (response == null) throw const HttpException('Station unavailable');
      text = response;
    } else {
      final request = await client.postUrl(
        profile.origin.resolve('/api/v1/catalog/$path'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(data)));
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      text = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw HttpException('Station refused request (${response.statusCode})');
      }
    }
    final result = jsonDecode(text);
    if (result is! Map<String, dynamic> ||
        result['installationId'] != profile.installation) {
      throw const FormatException('Wrong installation');
    }
    return result;
  }

  Future<void> enroll(String ownerBearer, String challenge) async {
    final result = await _send(ownerBearer, 'enroll', {'challenge': challenge});
    if (result['enrolled'] != true) {
      throw const FormatException('Enrollment unconfirmed');
    }
  }

  Future<({String receiptId, int totalSen, int changeSen})> practiceReceipt(
    String bearer,
    String requestId,
    String shiftId,
  ) async {
    final result = await _send(bearer, 'receipt', {
      'requestId': requestId,
      'shiftId': shiftId,
    });
    return _verifyReceipt(result, requestId, shiftId);
  }

  /// Destructive read. Hold on any error, including an ambiguous timeout.
  Future<Map<String, dynamic>> claimPracticePair(
    String bearer,
    String requestId,
    String shiftId,
    String expectedReceipt,
  ) async {
    final pair = await _send(bearer, 'dispatch', {
      'receiptId': expectedReceipt,
      'requestId': requestId,
      'shiftId': shiftId,
    });
    final ids = pair['attempts'];
    final uuid = RegExp(r'^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
    if (ids is! Map<String, dynamic> ||
        ids['receipt'] is! String ||
        !uuid.hasMatch(ids['receipt']) ||
        ids['kitchen'] is! String ||
        !uuid.hasMatch(ids['kitchen']) ||
        ids['receipt'] == ids['kitchen']) {
      throw const FormatException('Hold unverified print attempts');
    }
    final sale = pair['sale'];
    final ticket = pair['ticket'];
    if (sale is! Map<String, dynamic> ||
        ticket is! Map<String, dynamic> ||
        sale['installationId'] != profile.installation ||
        _verifyReceipt(sale, requestId, shiftId).receiptId != expectedReceipt ||
        sale['orderId'] is! String ||
        sale['orderId'] != ticket['orderId'] ||
        sale['orderNumber'] is! String ||
        sale['orderNumber'] != ticket['orderNumber'] ||
        ticket['stage'] != 'queued' ||
        ticket['revision'] != 1 ||
        ticket['eventId'] is! String ||
        ticket['items'] is! List ||
        (ticket['items'] as List).isEmpty) {
      throw const FormatException('Hold print pair for review');
    }
    return pair;
  }

  ({String receiptId, int totalSen, int changeSen}) _verifyReceipt(
    Map<String, dynamic> result,
    String requestId,
    String shiftId,
  ) {
    final receipt = result['receiptId'];
    final tender = result['tenderedSen'];
    final change = result['changeSen'];
    final total = result['totalSen'];
    if (result['practice'] != true ||
        result['status'] != 'paid' ||
        result['requestId'] != requestId ||
        result['shiftId'] != shiftId ||
        result['outletId'] != 'outlet-${profile.installation}' ||
        receipt is! String ||
        !RegExp(r'^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
            .hasMatch(receipt) ||
        tender is! int ||
        total is! int ||
        total <= 0 ||
        change is! int ||
        change < 0 ||
        tender - total != change) {
      throw const FormatException('Unverified practice receipt');
    }
    return (receiptId: receipt, totalSen: total, changeSen: change);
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
    final rawExpiry = result['expiresAt'];
    final expiry = rawExpiry is String ? DateTime.tryParse(rawExpiry) : null;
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
