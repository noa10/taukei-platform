// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sale_response_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

const SaleResponseDtoStatusEnum _$saleResponseDtoStatusEnum_paid =
    const SaleResponseDtoStatusEnum._('paid');

SaleResponseDtoStatusEnum _$saleResponseDtoStatusEnumValueOf(String name) {
  switch (name) {
    case 'paid':
      return _$saleResponseDtoStatusEnum_paid;
    default:
      throw ArgumentError(name);
  }
}

final BuiltSet<SaleResponseDtoStatusEnum> _$saleResponseDtoStatusEnumValues =
    BuiltSet<SaleResponseDtoStatusEnum>(const <SaleResponseDtoStatusEnum>[
  _$saleResponseDtoStatusEnum_paid,
]);

Serializer<SaleResponseDtoStatusEnum> _$saleResponseDtoStatusEnumSerializer =
    _$SaleResponseDtoStatusEnumSerializer();

class _$SaleResponseDtoStatusEnumSerializer
    implements PrimitiveSerializer<SaleResponseDtoStatusEnum> {
  static const Map<String, Object> _toWire = const <String, Object>{
    'paid': 'paid',
  };
  static const Map<Object, String> _fromWire = const <Object, String>{
    'paid': 'paid',
  };

  @override
  final Iterable<Type> types = const <Type>[SaleResponseDtoStatusEnum];
  @override
  final String wireName = 'SaleResponseDtoStatusEnum';

  @override
  Object serialize(Serializers serializers, SaleResponseDtoStatusEnum object,
          {FullType specifiedType = FullType.unspecified}) =>
      _toWire[object.name] ?? object.name;

  @override
  SaleResponseDtoStatusEnum deserialize(
          Serializers serializers, Object serialized,
          {FullType specifiedType = FullType.unspecified}) =>
      SaleResponseDtoStatusEnum.valueOf(
          _fromWire[serialized] ?? (serialized is String ? serialized : ''));
}

class _$SaleResponseDto extends SaleResponseDto {
  @override
  final String saleId;
  @override
  final String receiptId;
  @override
  final String orderId;
  @override
  final String orderNumber;
  @override
  final Date businessDate;
  @override
  final int totalSen;
  @override
  final int tenderedSen;
  @override
  final int changeSen;
  @override
  final SaleResponseDtoStatusEnum status;
  @override
  final BuiltList<SaleReceiptLineResponseDto> lines;

  factory _$SaleResponseDto([void Function(SaleResponseDtoBuilder)? updates]) =>
      (SaleResponseDtoBuilder()..update(updates))._build();

  _$SaleResponseDto._(
      {required this.saleId,
      required this.receiptId,
      required this.orderId,
      required this.orderNumber,
      required this.businessDate,
      required this.totalSen,
      required this.tenderedSen,
      required this.changeSen,
      required this.status,
      required this.lines})
      : super._();
  @override
  SaleResponseDto rebuild(void Function(SaleResponseDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  SaleResponseDtoBuilder toBuilder() => SaleResponseDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is SaleResponseDto &&
        saleId == other.saleId &&
        receiptId == other.receiptId &&
        orderId == other.orderId &&
        orderNumber == other.orderNumber &&
        businessDate == other.businessDate &&
        totalSen == other.totalSen &&
        tenderedSen == other.tenderedSen &&
        changeSen == other.changeSen &&
        status == other.status &&
        lines == other.lines;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, saleId.hashCode);
    _$hash = $jc(_$hash, receiptId.hashCode);
    _$hash = $jc(_$hash, orderId.hashCode);
    _$hash = $jc(_$hash, orderNumber.hashCode);
    _$hash = $jc(_$hash, businessDate.hashCode);
    _$hash = $jc(_$hash, totalSen.hashCode);
    _$hash = $jc(_$hash, tenderedSen.hashCode);
    _$hash = $jc(_$hash, changeSen.hashCode);
    _$hash = $jc(_$hash, status.hashCode);
    _$hash = $jc(_$hash, lines.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'SaleResponseDto')
          ..add('saleId', saleId)
          ..add('receiptId', receiptId)
          ..add('orderId', orderId)
          ..add('orderNumber', orderNumber)
          ..add('businessDate', businessDate)
          ..add('totalSen', totalSen)
          ..add('tenderedSen', tenderedSen)
          ..add('changeSen', changeSen)
          ..add('status', status)
          ..add('lines', lines))
        .toString();
  }
}

class SaleResponseDtoBuilder
    implements Builder<SaleResponseDto, SaleResponseDtoBuilder> {
  _$SaleResponseDto? _$v;

  String? _saleId;
  String? get saleId => _$this._saleId;
  set saleId(String? saleId) => _$this._saleId = saleId;

  String? _receiptId;
  String? get receiptId => _$this._receiptId;
  set receiptId(String? receiptId) => _$this._receiptId = receiptId;

  String? _orderId;
  String? get orderId => _$this._orderId;
  set orderId(String? orderId) => _$this._orderId = orderId;

  String? _orderNumber;
  String? get orderNumber => _$this._orderNumber;
  set orderNumber(String? orderNumber) => _$this._orderNumber = orderNumber;

  Date? _businessDate;
  Date? get businessDate => _$this._businessDate;
  set businessDate(Date? businessDate) => _$this._businessDate = businessDate;

  int? _totalSen;
  int? get totalSen => _$this._totalSen;
  set totalSen(int? totalSen) => _$this._totalSen = totalSen;

  int? _tenderedSen;
  int? get tenderedSen => _$this._tenderedSen;
  set tenderedSen(int? tenderedSen) => _$this._tenderedSen = tenderedSen;

  int? _changeSen;
  int? get changeSen => _$this._changeSen;
  set changeSen(int? changeSen) => _$this._changeSen = changeSen;

  SaleResponseDtoStatusEnum? _status;
  SaleResponseDtoStatusEnum? get status => _$this._status;
  set status(SaleResponseDtoStatusEnum? status) => _$this._status = status;

  ListBuilder<SaleReceiptLineResponseDto>? _lines;
  ListBuilder<SaleReceiptLineResponseDto> get lines =>
      _$this._lines ??= ListBuilder<SaleReceiptLineResponseDto>();
  set lines(ListBuilder<SaleReceiptLineResponseDto>? lines) =>
      _$this._lines = lines;

  SaleResponseDtoBuilder() {
    SaleResponseDto._defaults(this);
  }

  SaleResponseDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _saleId = $v.saleId;
      _receiptId = $v.receiptId;
      _orderId = $v.orderId;
      _orderNumber = $v.orderNumber;
      _businessDate = $v.businessDate;
      _totalSen = $v.totalSen;
      _tenderedSen = $v.tenderedSen;
      _changeSen = $v.changeSen;
      _status = $v.status;
      _lines = $v.lines.toBuilder();
      _$v = null;
    }
    return this;
  }

  @override
  void replace(SaleResponseDto other) {
    _$v = other as _$SaleResponseDto;
  }

  @override
  void update(void Function(SaleResponseDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  SaleResponseDto build() => _build();

  _$SaleResponseDto _build() {
    _$SaleResponseDto _$result;
    try {
      _$result = _$v ??
          _$SaleResponseDto._(
            saleId: BuiltValueNullFieldError.checkNotNull(
                saleId, r'SaleResponseDto', 'saleId'),
            receiptId: BuiltValueNullFieldError.checkNotNull(
                receiptId, r'SaleResponseDto', 'receiptId'),
            orderId: BuiltValueNullFieldError.checkNotNull(
                orderId, r'SaleResponseDto', 'orderId'),
            orderNumber: BuiltValueNullFieldError.checkNotNull(
                orderNumber, r'SaleResponseDto', 'orderNumber'),
            businessDate: BuiltValueNullFieldError.checkNotNull(
                businessDate, r'SaleResponseDto', 'businessDate'),
            totalSen: BuiltValueNullFieldError.checkNotNull(
                totalSen, r'SaleResponseDto', 'totalSen'),
            tenderedSen: BuiltValueNullFieldError.checkNotNull(
                tenderedSen, r'SaleResponseDto', 'tenderedSen'),
            changeSen: BuiltValueNullFieldError.checkNotNull(
                changeSen, r'SaleResponseDto', 'changeSen'),
            status: BuiltValueNullFieldError.checkNotNull(
                status, r'SaleResponseDto', 'status'),
            lines: lines.build(),
          );
    } catch (_) {
      late String _$failedField;
      try {
        _$failedField = 'lines';
        lines.build();
      } catch (e) {
        throw BuiltValueNestedFieldError(
            r'SaleResponseDto', _$failedField, e.toString());
      }
      rethrow;
    }
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
