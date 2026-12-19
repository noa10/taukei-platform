// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sale_item_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

class _$SaleItemDto extends SaleItemDto {
  @override
  final String productId;
  @override
  final int quantity;
  @override
  final BuiltList<String>? modifierIds;

  factory _$SaleItemDto([void Function(SaleItemDtoBuilder)? updates]) =>
      (SaleItemDtoBuilder()..update(updates))._build();

  _$SaleItemDto._(
      {required this.productId, required this.quantity, this.modifierIds})
      : super._();
  @override
  SaleItemDto rebuild(void Function(SaleItemDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  SaleItemDtoBuilder toBuilder() => SaleItemDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is SaleItemDto &&
        productId == other.productId &&
        quantity == other.quantity &&
        modifierIds == other.modifierIds;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, productId.hashCode);
    _$hash = $jc(_$hash, quantity.hashCode);
    _$hash = $jc(_$hash, modifierIds.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'SaleItemDto')
          ..add('productId', productId)
          ..add('quantity', quantity)
          ..add('modifierIds', modifierIds))
        .toString();
  }
}

class SaleItemDtoBuilder implements Builder<SaleItemDto, SaleItemDtoBuilder> {
  _$SaleItemDto? _$v;

  String? _productId;
  String? get productId => _$this._productId;
  set productId(String? productId) => _$this._productId = productId;

  int? _quantity;
  int? get quantity => _$this._quantity;
  set quantity(int? quantity) => _$this._quantity = quantity;

  ListBuilder<String>? _modifierIds;
  ListBuilder<String> get modifierIds =>
      _$this._modifierIds ??= ListBuilder<String>();
  set modifierIds(ListBuilder<String>? modifierIds) =>
      _$this._modifierIds = modifierIds;

  SaleItemDtoBuilder() {
    SaleItemDto._defaults(this);
  }

  SaleItemDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _productId = $v.productId;
      _quantity = $v.quantity;
      _modifierIds = $v.modifierIds?.toBuilder();
      _$v = null;
    }
    return this;
  }

  @override
  void replace(SaleItemDto other) {
    _$v = other as _$SaleItemDto;
  }

  @override
  void update(void Function(SaleItemDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  SaleItemDto build() => _build();

  _$SaleItemDto _build() {
    _$SaleItemDto _$result;
    try {
      _$result = _$v ??
          _$SaleItemDto._(
            productId: BuiltValueNullFieldError.checkNotNull(
                productId, r'SaleItemDto', 'productId'),
            quantity: BuiltValueNullFieldError.checkNotNull(
                quantity, r'SaleItemDto', 'quantity'),
            modifierIds: _modifierIds?.build(),
          );
    } catch (_) {
      late String _$failedField;
      try {
        _$failedField = 'modifierIds';
        _modifierIds?.build();
      } catch (e) {
        throw BuiltValueNestedFieldError(
            r'SaleItemDto', _$failedField, e.toString());
      }
      rethrow;
    }
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
