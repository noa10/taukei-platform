// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'api_error_dto.dart';

// **************************************************************************
// BuiltValueGenerator
// **************************************************************************

class _$ApiErrorDto extends ApiErrorDto {
  @override
  final String code;
  @override
  final String message;
  @override
  final int statusCode;

  factory _$ApiErrorDto([void Function(ApiErrorDtoBuilder)? updates]) =>
      (ApiErrorDtoBuilder()..update(updates))._build();

  _$ApiErrorDto._(
      {required this.code, required this.message, required this.statusCode})
      : super._();
  @override
  ApiErrorDto rebuild(void Function(ApiErrorDtoBuilder) updates) =>
      (toBuilder()..update(updates)).build();

  @override
  ApiErrorDtoBuilder toBuilder() => ApiErrorDtoBuilder()..replace(this);

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) return true;
    return other is ApiErrorDto &&
        code == other.code &&
        message == other.message &&
        statusCode == other.statusCode;
  }

  @override
  int get hashCode {
    var _$hash = 0;
    _$hash = $jc(_$hash, code.hashCode);
    _$hash = $jc(_$hash, message.hashCode);
    _$hash = $jc(_$hash, statusCode.hashCode);
    _$hash = $jf(_$hash);
    return _$hash;
  }

  @override
  String toString() {
    return (newBuiltValueToStringHelper(r'ApiErrorDto')
          ..add('code', code)
          ..add('message', message)
          ..add('statusCode', statusCode))
        .toString();
  }
}

class ApiErrorDtoBuilder implements Builder<ApiErrorDto, ApiErrorDtoBuilder> {
  _$ApiErrorDto? _$v;

  String? _code;
  String? get code => _$this._code;
  set code(String? code) => _$this._code = code;

  String? _message;
  String? get message => _$this._message;
  set message(String? message) => _$this._message = message;

  int? _statusCode;
  int? get statusCode => _$this._statusCode;
  set statusCode(int? statusCode) => _$this._statusCode = statusCode;

  ApiErrorDtoBuilder() {
    ApiErrorDto._defaults(this);
  }

  ApiErrorDtoBuilder get _$this {
    final $v = _$v;
    if ($v != null) {
      _code = $v.code;
      _message = $v.message;
      _statusCode = $v.statusCode;
      _$v = null;
    }
    return this;
  }

  @override
  void replace(ApiErrorDto other) {
    _$v = other as _$ApiErrorDto;
  }

  @override
  void update(void Function(ApiErrorDtoBuilder)? updates) {
    if (updates != null) updates(this);
  }

  @override
  ApiErrorDto build() => _build();

  _$ApiErrorDto _build() {
    final _$result = _$v ??
        _$ApiErrorDto._(
          code: BuiltValueNullFieldError.checkNotNull(
              code, r'ApiErrorDto', 'code'),
          message: BuiltValueNullFieldError.checkNotNull(
              message, r'ApiErrorDto', 'message'),
          statusCode: BuiltValueNullFieldError.checkNotNull(
              statusCode, r'ApiErrorDto', 'statusCode'),
        );
    replace(_$result);
    return _$result;
  }
}

// ignore_for_file: deprecated_member_use_from_same_package,type=lint
