// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sale_receipt_line_response_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

class _$SaleReceiptLineResponseDto extends SaleReceiptLineResponseDto {
  @override
  final int lineNumber;
  @override
  final String productId;
  @override
  final String name;
  @override
  final int quantity;
  @override
  final int unitPriceSen;
  @override
  final BuiltList<SaleModifierResponseDto> modifiers;
  @override
  final int lineTotalSen;

  factory _$SaleReceiptLineResponseDto(
          [void Function(SaleReceiptLineResponseDtoBuilder)? updates]) =>
      (SaleReceiptLineResponseDtoBuilder()..update(updates))._build();

  _$SaleReceiptLineResponseDto._(
      {required this.lineNumber,
      required this.productId,
      required this.name,
      required this.quantity,
      required this.unitPriceSen,
      required this.modifiers,
      required this.lineTotalSen})
      : super._();
  @override
  SaleReceiptLineResponseDto rebuild(
          void Function(SaleReceiptLineResponseDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  SaleReceiptLineResponseDtoBuilder toBuilder() =>
      SaleReceiptLineResponseDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is SaleReceiptLineResponseDto &&
        lineNumber == other.lineNumber &&
        productId == other.productId &&
        name == other.name &&
        quantity == other.quantity &&
        unitPriceSen == other.unitPriceSen &&
        modifiers == other.modifiers &&
        lineTotalSen == other.lineTotalSen;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, lineNumber.hashCode);
    _$hash = $jc(_$hash, productId.hashCode);
    _$hash = $jc(_$hash, name.hashCode);
    _$hash = $jc(_$hash, quantity.hashCode);
    _$hash = $jc(_$hash, unitPriceSen.hashCode);
    _$hash = $jc(_$hash, modifiers.hashCode);
    _$hash = $jc(_$hash, lineTotalSen.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'SaleReceiptLineResponseDto')
          ..add('lineNumber', lineNumber)
          ..add('productId', productId)
          ..add('name', name)
          ..add('quantity', quantity)
          ..add('unitPriceSen', unitPriceSen)
          ..add('modifiers', modifiers)
          ..add('lineTotalSen', lineTotalSen))
        .toString();
  }
}

class SaleReceiptLineResponseDtoBuilder
    implements
        Builder<SaleReceiptLineResponseDto, SaleReceiptLineResponseDtoBuilder> {
  _$SaleReceiptLineResponseDto? _$v;

  int? _lineNumber;
  int? get lineNumber => _$this._lineNumber;
  set lineNumber(int? lineNumber) => _$this._lineNumber = lineNumber;

  String? _productId;
  String? get productId => _$this._productId;
  set productId(String? productId) => _$this._productId = productId;

  String? _name;
  String? get name => _$this._name;
  set name(String? name) => _$this._name = name;

  int? _quantity;
  int? get quantity => _$this._quantity;
  set quantity(int? quantity) => _$this._quantity = quantity;

  int? _unitPriceSen;
  int? get unitPriceSen => _$this._unitPriceSen;
  set unitPriceSen(int? unitPriceSen) => _$this._unitPriceSen = unitPriceSen;

  ListBuilder<SaleModifierResponseDto>? _modifiers;
  ListBuilder<SaleModifierResponseDto> get modifiers =>
      _$this._modifiers ??= ListBuilder<SaleModifierResponseDto>();
  set modifiers(ListBuilder<SaleModifierResponseDto>? modifiers) =>
      _$this._modifiers = modifiers;

  int? _lineTotalSen;
  int? get lineTotalSen => _$this._lineTotalSen;
  set lineTotalSen(int? lineTotalSen) => _$this._lineTotalSen = lineTotalSen;

  SaleReceiptLineResponseDtoBuilder() {
    SaleReceiptLineResponseDto._defaults(this);
  }

  SaleReceiptLineResponseDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _lineNumber = $v.lineNumber;
      _productId = $v.productId;
      _name = $v.name;
      _quantity = $v.quantity;
      _unitPriceSen = $v.unitPriceSen;
      _modifiers = $v.modifiers.toBuilder();
      _lineTotalSen = $v.lineTotalSen;
      _$v = null;
    }
    return this;
  }

  @override
  void replace(SaleReceiptLineResponseDto other) {
    _$v = other as _$SaleReceiptLineResponseDto;
  }

  @override
  void update(void Function(SaleReceiptLineResponseDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  SaleReceiptLineResponseDto build() => _build();

  _$SaleReceiptLineResponseDto _build() {
    _$SaleReceiptLineResponseDto _$result;
    try {
      _$result = _$v ??
          _$SaleReceiptLineResponseDto._(
            lineNumber: BuiltValueNullFieldError.checkNotNull(
                lineNumber, r'SaleReceiptLineResponseDto', 'lineNumber'),
            productId: BuiltValueNullFieldError.checkNotNull(
                productId, r'SaleReceiptLineResponseDto', 'productId'),
            name: BuiltValueNullFieldError.checkNotNull(
                name, r'SaleReceiptLineResponseDto', 'name'),
            quantity: BuiltValueNullFieldError.checkNotNull(
                quantity, r'SaleReceiptLineResponseDto', 'quantity'),
            unitPriceSen: BuiltValueNullFieldError.checkNotNull(
                unitPriceSen, r'SaleReceiptLineResponseDto', 'unitPriceSen'),
            modifiers: modifiers.build(),
            lineTotalSen: BuiltValueNullFieldError.checkNotNull(
                lineTotalSen, r'SaleReceiptLineResponseDto', 'lineTotalSen'),
          );
    } catch (_) {
      late String _$failedField;
      try {
        _$failedField = 'modifiers';
        modifiers.build();
      } catch (e) {
        throw BuiltValueNestedFieldError(
            r'SaleReceiptLineResponseDto', _$failedField, e.toString());
      }
      rethrow;
    }
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
