//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//

// ignore_for_file: unused_element
import 'package:taukei_api_client/src/model/sale_modifier_response_dto.dart';
import 'package:built_collection/built_collection.dart';
import 'package:built_value/built_value.dart';
import 'package:built_value/serializer.dart';

part 'sale_receipt_line_response_dto.g.dart';

/// SaleReceiptLineResponseDto
///
/// Properties:
/// * [lineNumber]
/// * [productId]
/// * [name]
/// * [quantity]
/// * [unitPriceSen] - Base price plus selected modifiers, in integer sen
/// * [modifiers]
/// * [lineTotalSen]
@BuiltValue()
abstract class SaleReceiptLineResponseDto implements Built<SaleReceiptLineResponseDto, SaleReceiptLineResponseDtoBuilder> {
  @BuiltValueField(wireName: r'lineNumber')
  int get lineNumber;

  @BuiltValueField(wireName: r'productId')
  String get productId;

  @BuiltValueField(wireName: r'name')
  String get name;

  @BuiltValueField(wireName: r'quantity')
  int get quantity;

  /// Base price plus selected modifiers, in integer sen
  @BuiltValueField(wireName: r'unitPriceSen')
  int get unitPriceSen;

  @BuiltValueField(wireName: r'modifiers')
  BuiltList<SaleModifierResponseDto> get modifiers;

  @BuiltValueField(wireName: r'lineTotalSen')
  int get lineTotalSen;

  SaleReceiptLineResponseDto._();

  factory SaleReceiptLineResponseDto([void updates(SaleReceiptLineResponseDtoBuilder b)]) = _$SaleReceiptLineResponseDto;

  @BuiltValueHook(initializeBuilder: true)
  static void _defaults(SaleReceiptLineResponseDtoBuilder b) => b;

  @BuiltValueSerializer(custom: true)
  static Serializer<SaleReceiptLineResponseDto> get serializer => _$SaleReceiptLineResponseDtoSerializer();
}

class _$SaleReceiptLineResponseDtoSerializer implements PrimitiveSerializer<SaleReceiptLineResponseDto> {
  @override
  final Iterable<Type> types = const [SaleReceiptLineResponseDto, _$SaleReceiptLineResponseDto];

  @override
  final String wireName = r'SaleReceiptLineResponseDto';

  Iterable<Object?> _serializeProperties(
    Serializers serializers,
    SaleReceiptLineResponseDto object, {
    FullType specifiedType = FullType.unspecified,
  }) sync* {
    yield r'lineNumber';
    yield serializers.serialize(
      object.lineNumber,
      specifiedType: const FullType(int),
    );
    yield r'productId';
    yield serializers.serialize(
      object.productId,
      specifiedType: const FullType(String),
    );
    yield r'name';
    yield serializers.serialize(
      object.name,
      specifiedType: const FullType(String),
    );
    yield r'quantity';
    yield serializers.serialize(
      object.quantity,
      specifiedType: const FullType(int),
    );
    yield r'unitPriceSen';
    yield serializers.serialize(
      object.unitPriceSen,
      specifiedType: const FullType(int),
    );
    yield r'modifiers';
    yield serializers.serialize(
      object.modifiers,
      specifiedType: const FullType(BuiltList, [FullType(SaleModifierResponseDto)]),
    );
    yield r'lineTotalSen';
    yield serializers.serialize(
      object.lineTotalSen,
      specifiedType: const FullType(int),
    );
  }

  @override
  Object serialize(
    Serializers serializers,
    SaleReceiptLineResponseDto object, {
    FullType specifiedType = FullType.unspecified,
  }) {
    return _serializeProperties(serializers, object, specifiedType: specifiedType).toList();
  }

  void _deserializeProperties(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
    required List<Object?> serializedList,
    required SaleReceiptLineResponseDtoBuilder result,
    required List<Object?> unhandled,
  }) {
    for (var i = 0; i < serializedList.length; i += 2) {
      final key = serializedList[i] as String;
      final value = serializedList[i + 1];
      switch (key) {
        case r'lineNumber':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.lineNumber = valueDes;
          break;
        case r'productId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.productId = valueDes;
          break;
        case r'name':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.name = valueDes;
          break;
        case r'quantity':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.quantity = valueDes;
          break;
        case r'unitPriceSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.unitPriceSen = valueDes;
          break;
        case r'modifiers':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(BuiltList, [FullType(SaleModifierResponseDto)]),
          ) as BuiltList<SaleModifierResponseDto>;
          result.modifiers.replace(valueDes);
          break;
        case r'lineTotalSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.lineTotalSen = valueDes;
          break;
        default:
          unhandled.add(key);
          unhandled.add(value);
          break;
      }
    }
  }

  @override
  SaleReceiptLineResponseDto deserialize(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
  }) {
    final result = SaleReceiptLineResponseDtoBuilder();
    final serializedList = (serialized as Iterable<Object?>).toList();
    final unhandled = <Object?>[];
    _deserializeProperties(
      serializers,
      serialized,
      specifiedType: specifiedType,
      serializedList: serializedList,
      unhandled: unhandled,
      result: result,
    );
    return result.build();
  }
}
