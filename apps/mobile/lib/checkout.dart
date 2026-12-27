import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:taukei_api_client/taukei_api_client.dart';
import 'package:uuid/uuid.dart';

const shiftId = 'shift-synthetic-001';
const cashier = 'staff-cashier-a';
const outlet = 'outlet-synthetic';
const merchant = 'merchant-synthetic';
const itemPrice = 1200;
const extraPrice = 300;
const total = itemPrice + extraPrice;
const tendered = 2000;

enum Installation {
  a(3101),
  b(3102);

  const Installation(this.port);
  final int port;
  String get secureOrigin => 'https://127.0.0.1:$port';
  String get origin => const String.fromEnvironment('TAUKEI_TRANSPORT') == 'mtls'
      ? secureOrigin
      : 'http://127.0.0.1:$port';
}

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

void _check(bool ok) {
  if (!ok) throw const FormatException('Invalid checkout record');
}

/// A single durable slot spans installations. Switching targets must never
/// make an unresolved checkout disappear.
@immutable
class Attempt {
  const Attempt._(this.site, this.checkoutId, this.key, [this.revision]);

  factory Attempt.begin(Installation site) =>
      Attempt._(site, const Uuid().v4(), const Uuid().v4());

  final Installation site;
  final String checkoutId;
  final String key;
  final String? revision;

  Attempt bind(String value) {
    _check(value.isNotEmpty && value.length <= 128);
    return Attempt._(site, checkoutId, key, value);
  }

  Map<String, dynamic> get body => {
    'checkoutId': checkoutId,
    'shiftId': shiftId,
    'items': [
      {
        'productId': 'nasi-lemak-ayam',
        'quantity': 1,
        'modifierIds': ['extra-ayam'],
      },
    ],
    'payment': {'method': 'cash', 'tenderedSen': tendered},
  };

  Map<String, dynamic> toJson() => {
    'v': 1,
    'site': site.name,
    'origin': site.origin,
    'merchant': merchant,
    'outlet': outlet,
    'staff': cashier,
    'checkoutId': checkoutId,
    'key': key,
    if (revision != null) 'revision': revision,
    'body': body,
  };

  factory Attempt.decode(Map<String, dynamic> data) {
    final attempt = Attempt._(
      Installation.values.byName(data['site']),
      data['checkoutId'],
      data['key'],
      data['revision'],
    );
    _check(
      (attempt.revision == null || (attempt.revision!.isNotEmpty && attempt.revision!.length <= 128)) &&
          _uuid.hasMatch(attempt.checkoutId) &&
          _uuid.hasMatch(attempt.key) &&
          attempt.checkoutId != attempt.key,
    );
    // Exact, versioned canonical payload. Never silently repair a damaged
    // body or submit a different menu/shift after an app upgrade.
    _check(jsonEncode(data) == jsonEncode(attempt.toJson()));
    return attempt;
  }
}

void validateReceipt(SaleResponseDto sale) {
  final day = sale.businessDate;
  _check(
    sale.status == SaleResponseDtoStatusEnum.paid &&
        _uuid.hasMatch(sale.orderId) &&
        _uuid.hasMatch(sale.receiptId) &&
        _uuid.hasMatch(sale.saleId) &&
        RegExp(r'^[1-9][0-9]*$').hasMatch(sale.orderNumber) &&
        day.toDateTime(utc: true).toDate() == day &&
        sale.totalSen == total &&
        sale.tenderedSen == tendered &&
        sale.changeSen == tendered - total &&
        sale.lines.length == 1,
  );
  final line = sale.lines.single;
  _check(
    line.lineNumber == 1 &&
        line.quantity == 1 &&
        line.productId == 'nasi-lemak-ayam' &&
        line.unitPriceSen == total &&
        line.lineTotalSen == total &&
        line.modifiers.length == 1 &&
        line.modifiers.single.id == 'extra-ayam' &&
        line.modifiers.single.priceSen == extraPrice,
  );
}

enum CheckoutMarker { handoverOpen, awaitingCash, cashConfirmed, conflict, changeGiven }

@immutable
class RecordSlot {
  const RecordSlot(
    this.attempt, {
    this.receipt,
    this.marker,
    this.cashRecorded = false,
    this.changeRecorded = false,
    this.lookupOnly = false,
    this.reconcile = false,
  });
  final Attempt attempt;
  final SaleResponseDto? receipt;
  final bool lookupOnly;
  final bool reconcile;
  final CheckoutMarker? marker;
  final bool cashRecorded;
  final bool changeRecorded;
  bool get cashAcknowledged =>
      cashRecorded || marker == CheckoutMarker.cashConfirmed;
  bool get changeAcknowledged =>
      changeRecorded || marker == CheckoutMarker.changeGiven;

  String encode() => jsonEncode({
    'attempt': attempt.toJson(),
    if (lookupOnly) 'lookupOnly': true,
    // Omit absent markers to preserve byte-for-byte CAS on existing journals.
    if (marker != null) 'marker': marker!.name,
    if (cashRecorded) 'cashRecorded': true,
    if (changeRecorded) 'changeRecorded': true,
    'reconcile': reconcile,
    'receipt': receipt == null
        ? null
        : standardSerializers.serializeWith(
            SaleResponseDto.serializer,
            receipt,
          ),
  });

  factory RecordSlot.decode(String encoded) {
    final data = jsonDecode(encoded) as Map<String, dynamic>;
    _check(!data.containsKey('lookupOnly') || data['lookupOnly'] == true);
    final receipt = standardSerializers.deserializeWith(
      SaleResponseDto.serializer,
      data['receipt'],
    );
    if (receipt != null) validateReceipt(receipt);
    final record = RecordSlot(
      Attempt.decode(data['attempt']),
      lookupOnly: data['lookupOnly'] ?? false,
      marker: data['marker'] == null
          ? null
          : CheckoutMarker.values.byName(data['marker']),
      cashRecorded: data['cashRecorded'] ?? false,
      changeRecorded: data['changeRecorded'] ?? false,
      reconcile: data['reconcile'],
      receipt: receipt,
    );
    _check(
      record.encode() == encoded &&
          (record.marker != CheckoutMarker.handoverOpen ||
              (record.reconcile && receipt == null && !record.cashAcknowledged)) &&
          (record.marker != CheckoutMarker.awaitingCash ||
              (receipt == null &&
                  !record.cashAcknowledged &&
                  !record.changeAcknowledged)) &&
          (!record.changeAcknowledged || receipt != null) &&
          !(record.reconcile && receipt != null) &&
          (record.marker != CheckoutMarker.cashConfirmed ||
              (!record.reconcile && receipt == null)) &&
          (record.marker != CheckoutMarker.conflict ||
              record.reconcile ||
              receipt != null),
    );
    return record;
  }
}

abstract interface class UpgradeJournal implements Journal {
  Future<RecordSlot> bindAfterSignIn(RecordSlot preview);
}

abstract interface class Journal {
  Future<RecordSlot?> read();
  Future<void> replace(RecordSlot? previous, RecordSlot? next);
}

abstract interface class IntentApi {
  Future<void> verifyPrepared(Attempt attempt);
  Future<String> prepareIntent(Attempt attempt);
}

abstract interface class RegisterApi implements IntentApi {
  Installation get site;
  Future<void> verifyShift();
  Future<void> signIn(String bearer);
  void signOut();
  Future<SaleResponseDto> post(Attempt attempt);
  Future<SaleResponseDto> lookup(Attempt attempt);
}

enum Failure implements Exception {
  access,
  released,
  missing,
  conflict,
  uncertain,
}
