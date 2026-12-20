// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'create_sale_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

class _$CreateSaleDto extends CreateSaleDto {
  @override
  final String checkoutId;
  @override
  final String shiftId;
  @override
  final BuiltList<SaleItemDto> items;
  @override
  final CashPaymentDto payment;

  factory _$CreateSaleDto([void Function(CreateSaleDtoBuilder)? updates]) =>
      (CreateSaleDtoBuilder()..update(updates))._build();

  _$CreateSaleDto._(
      {required this.checkoutId,
      required this.shiftId,
      required this.items,
      required this.payment})
      : super._();
  @override
  CreateSaleDto rebuild(void Function(CreateSaleDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  CreateSaleDtoBuilder toBuilder() => CreateSaleDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is CreateSaleDto &&
        checkoutId == other.checkoutId &&
        shiftId == other.shiftId &&
        items == other.items &&
        payment == other.payment;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, checkoutId.hashCode);
    _$hash = $jc(_$hash, shiftId.hashCode);
    _$hash = $jc(_$hash, items.hashCode);
    _$hash = $jc(_$hash, payment.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'CreateSaleDto')
          ..add('checkoutId', checkoutId)
          ..add('shiftId', shiftId)
          ..add('items', items)
          ..add('payment', payment))
        .toString();
  }
}

class CreateSaleDtoBuilder
    implements Builder<CreateSaleDto, CreateSaleDtoBuilder> {
  _$CreateSaleDto? _$v;

  String? _checkoutId;
  String? get checkoutId => _$this._checkoutId;
  set checkoutId(String? checkoutId) => _$this._checkoutId = checkoutId;

  String? _shiftId;
  String? get shiftId => _$this._shiftId;
  set shiftId(String? shiftId) => _$this._shiftId = shiftId;

  ListBuilder<SaleItemDto>? _items;
  ListBuilder<SaleItemDto> get items =>
      _$this._items ??= ListBuilder<SaleItemDto>();
  set items(ListBuilder<SaleItemDto>? items) => _$this._items = items;

  CashPaymentDtoBuilder? _payment;
  CashPaymentDtoBuilder get payment =>
      _$this._payment ??= CashPaymentDtoBuilder();
  set payment(CashPaymentDtoBuilder? payment) => _$this._payment = payment;

  CreateSaleDtoBuilder() {
    CreateSaleDto._defaults(this);
  }

  CreateSaleDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _checkoutId = $v.checkoutId;
      _shiftId = $v.shiftId;
      _items = $v.items.toBuilder();
      _payment = $v.payment.toBuilder();
      _$v = null;
    }
    return this;
  }

  @override
  void replace(CreateSaleDto other) {
    _$v = other as _$CreateSaleDto;
  }

  @override
  void update(void Function(CreateSaleDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  CreateSaleDto build() => _build();

  _$CreateSaleDto _build() {
    _$CreateSaleDto _$result;
    try {
      _$result = _$v ??
          _$CreateSaleDto._(
            checkoutId: BuiltValueNullFieldError.checkNotNull(
                checkoutId, r'CreateSaleDto', 'checkoutId'),
            shiftId: BuiltValueNullFieldError.checkNotNull(
                shiftId, r'CreateSaleDto', 'shiftId'),
            items: items.build(),
            payment: payment.build(),
          );
    } catch (_) {
      late String _$failedField;
      try {
        _$failedField = 'items';
        items.build();
        _$failedField = 'payment';
        payment.build();
      } catch (e) {
        throw BuiltValueNestedFieldError(
            r'CreateSaleDto', _$failedField, e.toString());
      }
      rethrow;
    }
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
