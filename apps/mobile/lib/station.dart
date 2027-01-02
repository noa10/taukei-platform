import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'opening.dart';
import 'release_profile.dart';

/// Original checkout values retained by the caller before submission.
typedef PracticeAmounts = ({int totalSen, int tenderedSen});
typedef MenuOption = ({String id, String name, int price});
typedef MenuProduct = ({
  String category,
  MenuOption item,
  List<MenuOption> options,
});
typedef PracticeReceipt = ({String receiptId, int totalSen, int changeSen});

class OpeningRefused implements Exception {
  final int status;
  final String? code;
  const OpeningRefused(this.status, [this.code]);
}

/// Qualification only. No settlement or automatic retries.
class StationClient {
  static final RegExp _uuid = RegExp(
    r'^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
  );
  static final RegExp _shift = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
  static final RegExp _orderNumber = RegExp(r'^[1-9][0-9]{0,18}$');
  static const int _maxMoney = 2147483647;

  final ReleaseProfile profile;
  final HttpClient? _http;
  StationClient.hardware(this.profile) : _http = null;
  StationClient(this.profile, SecurityContext context)
    : _http = (HttpClient(context: context)
        ..connectionTimeout = const Duration(seconds: 5)
        ..findProxy = ((_) => 'DIRECT'));

  void close() => _http?.close(force: true);

  static const _openingOps = {
    'opening-scope',
    'opening',
    'opening-lookup',
    'opening-reconcile',
  };

  static ({int status, String? code})? _refusal(Object? details) {
    if (details is int) return (status: details, code: null);
    if (details is Map) {
      final status = details['status'];
      final code = details['code'];
      if (status is int && (code == null || code is String)) {
        return (status: status, code: code as String?);
      }
    }
    return null;
  }

  static String? _errorCode(String text) {
    try {
      final body = jsonDecode(text);
      if (body is Map && body['code'] is String) return body['code'] as String;
    } on FormatException {
      // Non-JSON refusal bodies carry no typed code.
    }
    return null;
  }

  static Never _refused(String path, int status, String? code) {
    if (_openingOps.contains(path)) throw OpeningRefused(status, code);
    if (path == 'open' && (status == 403 || status == 409)) {
      throw OpeningRefused(status);
    }
    throw HttpException('Station refused request ($status)');
  }

  Future<Map<String, dynamic>> _send(
    String bearer,
    String path,
    Map<String, dynamic> data, {
    String? expectedFingerprint,
  }) async {
    final client = _http;
    final isGet = path == 'catalog' || path == 'opening-scope';
    final String text;
    if (client == null) {
      try {
        final response = await const MethodChannel('taukei/station')
            .invokeMethod<String>('post', {
              'site': profile.installation,
              'host': profile.origin.host,
              'op': path,
              'bearer': bearer,
              'expectedFingerprint': ?expectedFingerprint,
              'body': utf8.encode(
                jsonEncode(isGet ? const <String, dynamic>{} : data),
              ),
            })
            .timeout(const Duration(seconds: 16));
        if (response == null) throw const HttpException('Station unavailable');
        text = response;
      } on MissingPluginException {
        throw const HttpException('Station unavailable');
      } on PlatformException catch (error) {
        if (error.code == 'REFUSED') {
          final refusal = _refusal(error.details);
          if (refusal != null) _refused(path, refusal.status, refusal.code);
        }
        throw const HttpException('Station unavailable');
      } on TimeoutException {
        throw const HttpException('Station unavailable');
      }
    } else {
      final request = switch (path) {
        'catalog' => await client.getUrl(
          profile.origin.resolve('/api/v1/catalog'),
        ),
        'opening-scope' => await client.getUrl(
          profile.origin.resolve('/api/v1/catalog/opening/scope'),
        ),
        'opening-lookup' => await client.postUrl(
          profile.origin.resolve('/api/v1/catalog/opening/lookup'),
        ),
        'opening-reconcile' => await client.postUrl(
          profile.origin.resolve('/api/v1/catalog/opening/reconcile'),
        ),
        _ => await client.postUrl(
          profile.origin.resolve('/api/v1/catalog/$path'),
        ),
      };
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      request.headers.contentType = ContentType.json;
      if (!isGet) request.add(utf8.encode(jsonEncode(data)));
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      text = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        _refused(path, response.statusCode, _errorCode(text));
      }
    }
    final result = jsonDecode(text);
    if (result is! Map<String, dynamic> ||
        result['installationId'] != profile.installation) {
      throw const FormatException('Wrong installation');
    }
    return result;
  }

  void _requirePracticeOpening() {
    if (const String.fromEnvironment('TAUKEI_CASH_LAB') != 'synthetic') {
      throw const FormatException('Practice disabled');
    }
  }

  /// Authenticated read-only scope. Every bound identity field is server
  /// derived and validated before any opening intent may be persisted.
  Future<OpeningScope> openingScope(String bearer) async {
    _requirePracticeOpening();
    if (bearer.trim().isEmpty) {
      throw const FormatException('Invalid opening scope');
    }
    final result = await _send(bearer, 'opening-scope', const {});
    return OpeningScope.parse(result, profile);
  }

  /// Preserve the original tokenless binding across every typed operation.
  /// The request-only scope excludes the GET response envelope.
  Map<String, dynamic> _openingBody(OpeningScope scope, OpeningIntent intent) {
    OpeningScope.parse(scope.toJson(), profile);
    OpeningIntent.fromMap(intent.toJson());
    return {
      ...intent.toJson(),
      'expectedScope': scope.toExpectedScope(),
    };
  }

  /// Submit the exact persisted opening intent. A refusal status is not proof
  /// of non-commitment; resolve only through exact lookup or reconciliation.
  Future<OpeningEvidence> submitOpening(
    String bearer,
    OpeningScope scope,
    OpeningIntent intent,
  ) async {
    _requirePracticeOpening();
    if (bearer.trim().isEmpty) {
      throw const FormatException('Invalid opening intent');
    }
    final result = await _send(
      bearer,
      'opening',
      _openingBody(scope, intent),
      expectedFingerprint: scope.deviceFingerprint,
    );
    return OpeningEvidence.verify(result, scope: scope, intent: intent);
  }

  /// Strictly read-only exact lookup for the persisted binding.
  Future<OpeningEvidence> lookupOpening(
    String bearer,
    OpeningScope scope,
    OpeningIntent intent,
  ) async {
    _requirePracticeOpening();
    if (bearer.trim().isEmpty) {
      throw const FormatException('Invalid opening intent');
    }
    final result = await _send(
      bearer,
      'opening-lookup',
      _openingBody(scope, intent),
      expectedFingerprint: scope.deviceFingerprint,
    );
    return OpeningEvidence.verify(result, scope: scope, intent: intent);
  }

  /// Explicit reconciliation: may record an immutable no-opening fence.
  Future<OpeningEvidence> reconcileOpening(
    String bearer,
    OpeningScope scope,
    OpeningIntent intent,
  ) async {
    _requirePracticeOpening();
    if (bearer.trim().isEmpty) {
      throw const FormatException('Invalid opening intent');
    }
    final result = await _send(
      bearer,
      'opening-reconcile',
      _openingBody(scope, intent),
      expectedFingerprint: scope.deviceFingerprint,
    );
    return OpeningEvidence.verify(result, scope: scope, intent: intent);
  }

  Future<void> openPractice(
    String bearer,
    String shiftId,
    int openingSen,
  ) async {
    if (const String.fromEnvironment('TAUKEI_CASH_LAB') != 'synthetic') {
      throw const FormatException('Practice disabled');
    }
    if (bearer.trim().isEmpty ||
        !_shift.hasMatch(shiftId) ||
        openingSen < 0 ||
        openingSen > 99999999) {
      throw const FormatException('Invalid practice opening');
    }
    final result = await _send(bearer, 'open', {
      'shiftId': shiftId,
      'openingSen': openingSen,
    });
    if (result['outletId'] != 'outlet-${profile.installation}' ||
        result['shiftId'] != shiftId ||
        result['openingSen'] is! int ||
        result['openingSen'] != openingSen ||
        result['practice'] != true ||
        result['status'] != 'open') {
      throw const FormatException('Unconfirmed practice opening');
    }
  }

  Future<List<({String name, int price})>> catalog(String bearer) async => [
    for (final product in await menu(bearer))
      (name: product.item.name, price: product.item.price),
  ];

  Future<List<MenuProduct>> menu(String bearer) async {
    final data = await _send(bearer, 'catalog', {});
    if (data['outletId'] != 'outlet-${profile.installation}' ||
        data['products'] is! List) {
      throw const FormatException('Wrong outlet');
    }
    MenuOption parse(dynamic raw, Set<String> ids) {
      if (raw
          case {
            'id': final String id,
            'name': final String name,
            'priceSen': final int price,
          }
          when _shift.hasMatch(id) &&
              ids.add(id) &&
              name.trim().isNotEmpty &&
              _money(price)) {
        return (id: id, name: name, price: price);
      }
      throw const FormatException('Invalid menu');
    }

    final ids = <String>{};
    final products = <MenuProduct>[];
    for (final raw in data['products'] as List) {
      final item = parse(raw, ids);
      final options = <String>{};
      final category = raw.containsKey('category')
          ? raw['category']
          : 'General';
      if (category is! String ||
          category.trim().isEmpty ||
          category.runes.length > 48 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(category) ||
          raw['modifiers'] is! List ||
          item.price == 0) {
        throw const FormatException('Invalid product');
      }
      products.add((
        category: category.trim(),
        item: item,
        options: [
          for (final option in raw['modifiers'] as List) parse(option, options),
        ],
      ));
    }
    return products;
  }

  Future<PracticeReceipt> practice(
    String bearer,
    String requestId,
    String shiftId,
    PracticeAmounts amounts,
  ) async {
    if (const String.fromEnvironment('TAUKEI_CASH_LAB') != 'synthetic') {
      throw const FormatException('Practice disabled');
    }
    final result = await _send(bearer, 'practice', {
      'requestId': requestId,
      'shiftId': shiftId,
      'tenderedSen': amounts.tenderedSen,
    });
    return _verifyReceipt(result, requestId, shiftId, amounts);
  }

  Future<PracticeReceipt?> recoverPractice(
    String bearer,
    String requestId,
    String shiftId,
    PracticeAmounts amounts, {
    required bool closeUnpaid,
  }) async {
    if (const String.fromEnvironment('TAUKEI_CASH_LAB') != 'synthetic') {
      throw const FormatException('Practice disabled');
    }
    final result = await _send(bearer, closeUnpaid ? 'reconcile' : 'receipt', {
      'requestId': requestId,
      'shiftId': shiftId,
    });
    if (result['practice'] == true &&
        result['status'] == 'abandoned' &&
        result['outletId'] == 'outlet-${profile.installation}' &&
        _isUuid(requestId) &&
        _shift.hasMatch(shiftId) &&
        result['requestId'] == requestId &&
        result['shiftId'] == shiftId) {
      return null;
    }
    return _verifyReceipt(result, requestId, shiftId, amounts);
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
    PracticeAmounts expected,
  ) async {
    final result = await _send(bearer, 'receipt', {
      'requestId': requestId,
      'shiftId': shiftId,
    });
    return _verifyReceipt(result, requestId, shiftId, expected);
  }

  /// Destructive read. Hold on any error, including an ambiguous timeout.
  Future<Map<String, dynamic>> claimPracticePair(
    String bearer,
    String requestId,
    String shiftId,
    String expectedReceipt,
    PracticeAmounts expected,
  ) async {
    if (!_isUuid(requestId) ||
        !_isUuid(expectedReceipt) ||
        requestId == expectedReceipt ||
        !_shift.hasMatch(shiftId) ||
        expected.totalSen <= 0 ||
        expected.tenderedSen < expected.totalSen ||
        !_money(expected.tenderedSen)) {
      throw const FormatException('Invalid practice claim');
    }
    final pair = await _send(bearer, 'dispatch', {
      'receiptId': expectedReceipt,
      'requestId': requestId,
      'shiftId': shiftId,
    });
    final ids = pair['attempts'];
    if (ids is! Map<String, dynamic> ||
        ids['receipt'] is! String ||
        !_uuid.hasMatch(ids['receipt'] as String) ||
        ids['kitchen'] is! String ||
        !_uuid.hasMatch(ids['kitchen'] as String) ||
        ids['receipt'] == ids['kitchen']) {
      throw const FormatException('Hold unverified print attempts');
    }
    final sale = pair['sale'];
    final ticket = pair['ticket'];
    if (sale is! Map<String, dynamic> || ticket is! Map<String, dynamic>) {
      throw const FormatException('Hold print pair for review');
    }
    final receipt = _verifyReceipt(sale, requestId, shiftId, expected);
    final orderId = sale['orderId'];
    final saleId = sale['saleId'];
    final eventId = ticket['eventId'];
    final orderNumber = sale['orderNumber'];
    if (sale['installationId'] != profile.installation ||
        receipt.receiptId != expectedReceipt ||
        orderId is! String ||
        saleId is! String ||
        eventId is! String ||
        orderNumber is! String ||
        ![
          orderId,
          receipt.receiptId,
          saleId,
          eventId,
          requestId,
        ].every(_isUuid) ||
        {
              orderId,
              receipt.receiptId,
              saleId,
              eventId,
              requestId,
              ids['receipt'],
              ids['kitchen'],
            }.length !=
            7 ||
        ticket['orderId'] != orderId ||
        ticket['orderNumber'] != orderNumber) {
      throw const FormatException('Hold print pair for review');
    }
    final expectedItems = _kitchenProof(ticket);
    final lines = sale['lines'];
    if (lines is! List || lines.length != expectedItems.length) {
      throw const FormatException('Hold print pair for review');
    }
    var sum = 0;
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final expected = expectedItems[index];
      if (line is! Map<String, dynamic> || line['lineNumber'] != index + 1) {
        throw const FormatException('Hold print pair for review');
      }
      final quantity = line['quantity'];
      final unit = line['unitPriceSen'];
      final lineTotal = line['lineTotalSen'];
      final name = line['name'];
      final lineModifiers = _modifierObjects(line['modifiers']);
      if (quantity is! int ||
          unit is! int ||
          lineTotal is! int ||
          !_money(unit) ||
          !_money(lineTotal) ||
          name != expected['name'] ||
          quantity != expected['quantity'] ||
          !_sameStrings(lineModifiers, expected['modifiers'] as List<String>) ||
          unit * quantity != lineTotal) {
        throw const FormatException('Hold print pair for review');
      }
      sum += lineTotal;
      if (sum > _maxMoney) {
        throw const FormatException('Hold print pair for review');
      }
    }
    if (sum != receipt.totalSen) {
      throw const FormatException('Hold print pair for review');
    }
    return pair;
  }

  ({String receiptId, int totalSen, int changeSen}) _verifyReceipt(
    Map<String, dynamic> result,
    String requestId,
    String shiftId,
    PracticeAmounts expected,
  ) {
    final receipt = result['receiptId'];
    final tender = result['tenderedSen'];
    final change = result['changeSen'];
    final total = result['totalSen'];
    if (!_isUuid(requestId) ||
        !_shift.hasMatch(shiftId) ||
        result['practice'] != true ||
        result['status'] != 'paid' ||
        result['requestId'] != requestId ||
        result['shiftId'] != shiftId ||
        result['outletId'] != 'outlet-${profile.installation}' ||
        receipt is! String ||
        !_isUuid(receipt) ||
        total != expected.totalSen ||
        tender != expected.tenderedSen ||
        tender is! int ||
        total is! int ||
        total <= 0 ||
        !_money(total) ||
        !_money(tender) ||
        change is! int ||
        change < 0 ||
        !_money(change) ||
        tender - total != change) {
      throw const FormatException('Unverified practice receipt');
    }
    return (receiptId: receipt, totalSen: total, changeSen: change);
  }

  static bool _isUuid(String value) => _uuid.hasMatch(value);
  static bool _money(int value) => value >= 0 && value <= _maxMoney;
  static bool _printable(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= 96 &&
      value.trim().isNotEmpty &&
      value.codeUnits.every((unit) => unit >= 0x20 && unit <= 0x7e);

  static List<String> _modifierNames(Object? value) {
    if (value is! List || value.length > 10) {
      throw const FormatException('Hold print pair for review');
    }
    final names = <String>[];
    for (final modifier in value) {
      if (modifier is! String || !_printable(modifier)) {
        throw const FormatException('Hold print pair for review');
      }
      names.add(modifier);
    }
    return names;
  }

  static List<String> _modifierObjects(Object? value) {
    if (value is! List || value.length > 10) {
      throw const FormatException('Hold print pair for review');
    }
    final names = <String>[];
    for (final modifier in value) {
      if (modifier is! Map<String, dynamic> || !_printable(modifier['name'])) {
        throw const FormatException('Hold print pair for review');
      }
      names.add(modifier['name'] as String);
    }
    return names;
  }

  static bool _sameStrings(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  static List<Map<String, Object>> _kitchenProof(Map<String, dynamic> ticket) {
    final orderNumber = ticket['orderNumber'];
    final items = ticket['items'];
    if (ticket['schemaVersion'] != 1 ||
        ticket['type'] != 'order.updated' ||
        ticket['stage'] != 'queued' ||
        ticket['revision'] != 1 ||
        orderNumber is! String ||
        !_orderNumber.hasMatch(orderNumber) ||
        items is! List ||
        items.isEmpty ||
        items.length > 50) {
      throw const FormatException('Hold print pair for review');
    }
    final projected = <Map<String, Object>>[];
    var printLines = 2;
    for (final item in items) {
      if (item is! Map<String, dynamic> || item.length != 3) {
        throw const FormatException('Hold print pair for review');
      }
      final quantity = item['quantity'];
      final name = item['name'];
      final modifiers = _modifierNames(item['modifiers']);
      if (quantity is! int ||
          quantity < 1 ||
          quantity > 999 ||
          name is! String ||
          !_printable(name)) {
        throw const FormatException('Hold print pair for review');
      }
      final width = 32 - '$quantity x '.length;
      printLines += (name.length + width - 1) ~/ width;
      for (final modifier in modifiers) {
        printLines += (modifier.length + 27) ~/ 28;
      }
      projected.add({
        'quantity': quantity,
        'name': name,
        'modifiers': modifiers,
      });
    }
    // Two heading lines are followed by every wrapped item/modifier and one
    // closing line. Refuse an unexpected print expansion before admitting it.
    if (++printLines > 120) {
      throw const FormatException('Hold print pair for review');
    }
    return projected;
  }

  Future<int> quote(
    String bearer,
    String requestId,
    String shiftId,
    List<Map<String, dynamic>> items,
  ) async => (await quoteDetails(bearer, requestId, shiftId, items)).total;

  Future<({int total, DateTime expiry, Object? lines})> quoteDetails(
    String bearer,
    String requestId,
    String shiftId,
    List<Map<String, dynamic>> items, {
    DateTime Function()? now,
  }) async {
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
        !_money(total) ||
        expiry == null ||
        !expiry.isAfter(now?.call() ?? DateTime.now())) {
      throw const FormatException('Quote unavailable');
    }
    return (total: total, expiry: expiry, lines: result['items']);
  }
}
