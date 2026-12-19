//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//

// ignore_for_file: unused_element
import 'package:built_collection/built_collection.dart';
import 'package:built_value/built_value.dart';
import 'package:built_value/serializer.dart';

part 'cash_payment_dto.g.dart';

/// CashPaymentDto
///
/// Properties:
/// * [method]
/// * [tenderedSen] - Amount tendered in Malaysian sen
@BuiltValue()
abstract class CashPaymentDto implements Built<CashPaymentDto, CashPaymentDtoBuilder> {
  @BuiltValueField(wireName: r'method')
  CashPaymentDtoMethodEnum get method;
  // enum methodEnum {  cash,  };

  /// Amount tendered in Malaysian sen
  @BuiltValueField(wireName: r'tenderedSen')
  num get tenderedSen;

  CashPaymentDto._();

  factory CashPaymentDto([void updates(CashPaymentDtoBuilder b)]) = _$CashPaymentDto;

  @BuiltValueHook(initializeBuilder: true)
  static void _defaults(CashPaymentDtoBuilder b) => b;

  @BuiltValueSerializer(custom: true)
  static Serializer<CashPaymentDto> get serializer => _$CashPaymentDtoSerializer();
}

class _$CashPaymentDtoSerializer implements PrimitiveSerializer<CashPaymentDto> {
  @override
  final Iterable<Type> types = const [CashPaymentDto, _$CashPaymentDto];

  @override
  final String wireName = r'CashPaymentDto';

  Iterable<Object?> _serializeProperties(
    Serializers serializers,
    CashPaymentDto object, {
    FullType specifiedType = FullType.unspecified,
  }) sync* {
    yield r'method';
    yield serializers.serialize(
      object.method,
      specifiedType: const FullType(CashPaymentDtoMethodEnum),
    );
    yield r'tenderedSen';
    yield serializers.serialize(
      object.tenderedSen,
      specifiedType: const FullType(num),
    );
  }

  @override
  Object serialize(
    Serializers serializers,
    CashPaymentDto object, {
    FullType specifiedType = FullType.unspecified,
  }) {
    return _serializeProperties(serializers, object, specifiedType: specifiedType).toList();
  }

  void _deserializeProperties(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
    required List<Object?> serializedList,
    required CashPaymentDtoBuilder result,
    required List<Object?> unhandled,
  }) {
    for (var i = 0; i < serializedList.length; i += 2) {
      final key = serializedList[i] as String;
      final value = serializedList[i + 1];
      switch (key) {
        case r'method':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(CashPaymentDtoMethodEnum),
          ) as CashPaymentDtoMethodEnum;
          result.method = valueDes;
          break;
        case r'tenderedSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(num),
          ) as num;
          result.tenderedSen = valueDes;
          break;
        default:
          unhandled.add(key);
          unhandled.add(value);
          break;
      }
    }
  }

  @override
  CashPaymentDto deserialize(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
  }) {
    final result = CashPaymentDtoBuilder();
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

class CashPaymentDtoMethodEnum extends EnumClass {

  @BuiltValueEnumConst(wireName: r'cash')
  static const CashPaymentDtoMethodEnum cash = _$cashPaymentDtoMethodEnum_cash;

  static Serializer<CashPaymentDtoMethodEnum> get serializer => _$cashPaymentDtoMethodEnumSerializer;

  const CashPaymentDtoMethodEnum._(String name): super(name);

  static BuiltSet<CashPaymentDtoMethodEnum> get values => _$cashPaymentDtoMethodEnumValues;
  static CashPaymentDtoMethodEnum valueOf(String name) => _$cashPaymentDtoMethodEnumValueOf(name);
}
