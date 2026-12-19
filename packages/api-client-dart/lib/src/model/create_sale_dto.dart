//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//

// ignore_for_file: unused_element
import 'package:built_collection/built_collection.dart';
import 'package:taukei_api_client/src/model/sale_item_dto.dart';
import 'package:taukei_api_client/src/model/cash_payment_dto.dart';
import 'package:built_value/built_value.dart';
import 'package:built_value/serializer.dart';

part 'create_sale_dto.g.dart';

/// CreateSaleDto
///
/// Properties:
/// * [checkoutId] - Durable client-generated checkout identifier
/// * [shiftId]
/// * [items]
/// * [payment]
@BuiltValue()
abstract class CreateSaleDto implements Built<CreateSaleDto, CreateSaleDtoBuilder> {
  /// Durable client-generated checkout identifier
  @BuiltValueField(wireName: r'checkoutId')
  String get checkoutId;

  @BuiltValueField(wireName: r'shiftId')
  String get shiftId;

  @BuiltValueField(wireName: r'items')
  BuiltList<SaleItemDto> get items;

  @BuiltValueField(wireName: r'payment')
  CashPaymentDto get payment;

  CreateSaleDto._();

  factory CreateSaleDto([void updates(CreateSaleDtoBuilder b)]) = _$CreateSaleDto;

  @BuiltValueHook(initializeBuilder: true)
  static void _defaults(CreateSaleDtoBuilder b) => b;

  @BuiltValueSerializer(custom: true)
  static Serializer<CreateSaleDto> get serializer => _$CreateSaleDtoSerializer();
}

class _$CreateSaleDtoSerializer implements PrimitiveSerializer<CreateSaleDto> {
  @override
  final Iterable<Type> types = const [CreateSaleDto, _$CreateSaleDto];

  @override
  final String wireName = r'CreateSaleDto';

  Iterable<Object?> _serializeProperties(
    Serializers serializers,
    CreateSaleDto object, {
    FullType specifiedType = FullType.unspecified,
  }) sync* {
    yield r'checkoutId';
    yield serializers.serialize(
      object.checkoutId,
      specifiedType: const FullType(String),
    );
    yield r'shiftId';
    yield serializers.serialize(
      object.shiftId,
      specifiedType: const FullType(String),
    );
    yield r'items';
    yield serializers.serialize(
      object.items,
      specifiedType: const FullType(BuiltList, [FullType(SaleItemDto)]),
    );
    yield r'payment';
    yield serializers.serialize(
      object.payment,
      specifiedType: const FullType(CashPaymentDto),
    );
  }

  @override
  Object serialize(
    Serializers serializers,
    CreateSaleDto object, {
    FullType specifiedType = FullType.unspecified,
  }) {
    return _serializeProperties(serializers, object, specifiedType: specifiedType).toList();
  }

  void _deserializeProperties(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
    required List<Object?> serializedList,
    required CreateSaleDtoBuilder result,
    required List<Object?> unhandled,
  }) {
    for (var i = 0; i < serializedList.length; i += 2) {
      final key = serializedList[i] as String;
      final value = serializedList[i + 1];
      switch (key) {
        case r'checkoutId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.checkoutId = valueDes;
          break;
        case r'shiftId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.shiftId = valueDes;
          break;
        case r'items':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(BuiltList, [FullType(SaleItemDto)]),
          ) as BuiltList<SaleItemDto>;
          result.items.replace(valueDes);
          break;
        case r'payment':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(CashPaymentDto),
          ) as CashPaymentDto;
          result.payment.replace(valueDes);
          break;
        default:
          unhandled.add(key);
          unhandled.add(value);
          break;
      }
    }
  }

  @override
  CreateSaleDto deserialize(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
  }) {
    final result = CreateSaleDtoBuilder();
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
