// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sale_modifier_response_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

class _$SaleModifierResponseDto extends SaleModifierResponseDto {
  @override
  final String id;
  @override
  final String name;
  @override
  final num priceSen;

  factory _$SaleModifierResponseDto(
          [void Function(SaleModifierResponseDtoBuilder)? updates]) =>
      (SaleModifierResponseDtoBuilder()..update(updates))._build();

  _$SaleModifierResponseDto._(
      {required this.id, required this.name, required this.priceSen})
      : super._();
  @override
  SaleModifierResponseDto rebuild(
          void Function(SaleModifierResponseDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  SaleModifierResponseDtoBuilder toBuilder() =>
      SaleModifierResponseDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is SaleModifierResponseDto &&
        id == other.id &&
        name == other.name &&
        priceSen == other.priceSen;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, id.hashCode);
    _$hash = $jc(_$hash, name.hashCode);
    _$hash = $jc(_$hash, priceSen.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'SaleModifierResponseDto')
          ..add('id', id)
          ..add('name', name)
          ..add('priceSen', priceSen))
        .toString();
  }
}

class SaleModifierResponseDtoBuilder
    implements
        Builder<SaleModifierResponseDto, SaleModifierResponseDtoBuilder> {
  _$SaleModifierResponseDto? _$v;

  String? _id;
  String? get id => _$this._id;
  set id(String? id) => _$this._id = id;

  String? _name;
  String? get name => _$this._name;
  set name(String? name) => _$this._name = name;

  num? _priceSen;
  num? get priceSen => _$this._priceSen;
  set priceSen(num? priceSen) => _$this._priceSen = priceSen;

  SaleModifierResponseDtoBuilder() {
    SaleModifierResponseDto._defaults(this);
  }

  SaleModifierResponseDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _id = $v.id;
      _name = $v.name;
      _priceSen = $v.priceSen;
      _$v = null;
    }
    return this;
  }

  @override
  void replace(SaleModifierResponseDto other) {
    _$v = other as _$SaleModifierResponseDto;
  }

  @override
  void update(void Function(SaleModifierResponseDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  SaleModifierResponseDto build() => _build();

  _$SaleModifierResponseDto _build() {
    final _$result = _$v ??
        _$SaleModifierResponseDto._(
          id: BuiltValueNullFieldError.checkNotNull(
              id, r'SaleModifierResponseDto', 'id'),
          name: BuiltValueNullFieldError.checkNotNull(
              name, r'SaleModifierResponseDto', 'name'),
          priceSen: BuiltValueNullFieldError.checkNotNull(
              priceSen, r'SaleModifierResponseDto', 'priceSen'),
        );
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
