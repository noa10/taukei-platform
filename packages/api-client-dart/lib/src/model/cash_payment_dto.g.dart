// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'cash_payment_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

const CashPaymentDtoMethodEnum _$cashPaymentDtoMethodEnum_cash =
    const CashPaymentDtoMethodEnum._('cash');

CashPaymentDtoMethodEnum _$cashPaymentDtoMethodEnumValueOf(String name) {
  switch (name) {
    case 'cash':
      return _$cashPaymentDtoMethodEnum_cash;
    default:
      throw ArgumentError(name);
  }
}

final BuiltSet<CashPaymentDtoMethodEnum> _$cashPaymentDtoMethodEnumValues =
    BuiltSet<CashPaymentDtoMethodEnum>(const <CashPaymentDtoMethodEnum>[
  _$cashPaymentDtoMethodEnum_cash,
]);

Serializer<CashPaymentDtoMethodEnum> _$cashPaymentDtoMethodEnumSerializer =
    _$CashPaymentDtoMethodEnumSerializer();

class _$CashPaymentDtoMethodEnumSerializer
    implements PrimitiveSerializer<CashPaymentDtoMethodEnum> {
  static const Map<String, Object> _toWire = const <String, Object>{
    'cash': 'cash',
  };
  static const Map<Object, String> _fromWire = const <Object, String>{
    'cash': 'cash',
  };

  @override
  final Iterable<Type> types = const <Type>[CashPaymentDtoMethodEnum];
  @override
  final String wireName = 'CashPaymentDtoMethodEnum';

  @override
  Object serialize(Serializers serializers, CashPaymentDtoMethodEnum object,
          {FullType specifiedType = FullType.unspecified}) =>
      _toWire[object.name] ?? object.name;

  @override
  CashPaymentDtoMethodEnum deserialize(
          Serializers serializers, Object serialized,
          {FullType specifiedType = FullType.unspecified}) =>
      CashPaymentDtoMethodEnum.valueOf(
          _fromWire[serialized] ?? (serialized is String ? serialized : ''));
}

class _$CashPaymentDto extends CashPaymentDto {
  @override
  final CashPaymentDtoMethodEnum method;
  @override
  final num tenderedSen;

  factory _$CashPaymentDto([void Function(CashPaymentDtoBuilder)? updates]) =>
      (CashPaymentDtoBuilder()..update(updates))._build();

  _$CashPaymentDto._({required this.method, required this.tenderedSen})
      : super._();
  @override
  CashPaymentDto rebuild(void Function(CashPaymentDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  CashPaymentDtoBuilder toBuilder() => CashPaymentDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is CashPaymentDto &&
        method == other.method &&
        tenderedSen == other.tenderedSen;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, method.hashCode);
    _$hash = $jc(_$hash, tenderedSen.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'CashPaymentDto')
          ..add('method', method)
          ..add('tenderedSen', tenderedSen))
        .toString();
  }
}

class CashPaymentDtoBuilder
    implements Builder<CashPaymentDto, CashPaymentDtoBuilder> {
  _$CashPaymentDto? _$v;

  CashPaymentDtoMethodEnum? _method;
  CashPaymentDtoMethodEnum? get method => _$this._method;
  set method(CashPaymentDtoMethodEnum? method) => _$this._method = method;

  num? _tenderedSen;
  num? get tenderedSen => _$this._tenderedSen;
  set tenderedSen(num? tenderedSen) => _$this._tenderedSen = tenderedSen;

  CashPaymentDtoBuilder() {
    CashPaymentDto._defaults(this);
  }

  CashPaymentDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _method = $v.method;
      _tenderedSen = $v.tenderedSen;
      _$v = null;
    }
    return this;
  }

  @override
  void replace(CashPaymentDto other) {
    _$v = other as _$CashPaymentDto;
  }

  @override
  void update(void Function(CashPaymentDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  CashPaymentDto build() => _build();

  _$CashPaymentDto _build() {
    final _$result = _$v ??
        _$CashPaymentDto._(
          method: BuiltValueNullFieldError.checkNotNull(
              method, r'CashPaymentDto', 'method'),
          tenderedSen: BuiltValueNullFieldError.checkNotNull(
              tenderedSen, r'CashPaymentDto', 'tenderedSen'),
        );
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
