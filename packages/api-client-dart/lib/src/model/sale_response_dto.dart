//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//

// ignore_for_file: unused_element
import 'package:built_collection/built_collection.dart';
import 'package:taukei_api_client/src/model/date.dart';
import 'package:taukei_api_client/src/model/sale_receipt_line_response_dto.dart';
import 'package:built_value/built_value.dart';
import 'package:built_value/serializer.dart';

part 'sale_response_dto.g.dart';

/// SaleResponseDto
///
/// Properties:
/// * [saleId]
/// * [receiptId]
/// * [orderId]
/// * [orderNumber] - Installation-local human-readable order number
/// * [businessDate] - Kuala Lumpur business date
/// * [totalSen] - Server-calculated total in integer sen
/// * [tenderedSen]
/// * [changeSen]
/// * [status]
/// * [lines]
@BuiltValue()
abstract class SaleResponseDto implements Built<SaleResponseDto, SaleResponseDtoBuilder> {
  @BuiltValueField(wireName: r'saleId')
  String get saleId;

  @BuiltValueField(wireName: r'receiptId')
  String get receiptId;

  @BuiltValueField(wireName: r'orderId')
  String get orderId;

  /// Installation-local human-readable order number
  @BuiltValueField(wireName: r'orderNumber')
  String get orderNumber;

  /// Kuala Lumpur business date
  @BuiltValueField(wireName: r'businessDate')
  Date get businessDate;

  /// Server-calculated total in integer sen
  @BuiltValueField(wireName: r'totalSen')
  int get totalSen;

  @BuiltValueField(wireName: r'tenderedSen')
  int get tenderedSen;

  @BuiltValueField(wireName: r'changeSen')
  int get changeSen;

  @BuiltValueField(wireName: r'status')
  SaleResponseDtoStatusEnum get status;
  // enum statusEnum {  paid,  };

  @BuiltValueField(wireName: r'lines')
  BuiltList<SaleReceiptLineResponseDto> get lines;

  SaleResponseDto._();

  factory SaleResponseDto([void updates(SaleResponseDtoBuilder b)]) = _$SaleResponseDto;

  @BuiltValueHook(initializeBuilder: true)
  static void _defaults(SaleResponseDtoBuilder b) => b;

  @BuiltValueSerializer(custom: true)
  static Serializer<SaleResponseDto> get serializer => _$SaleResponseDtoSerializer();
}

class _$SaleResponseDtoSerializer implements PrimitiveSerializer<SaleResponseDto> {
  @override
  final Iterable<Type> types = const [SaleResponseDto, _$SaleResponseDto];

  @override
  final String wireName = r'SaleResponseDto';

  Iterable<Object?> _serializeProperties(
    Serializers serializers,
    SaleResponseDto object, {
    FullType specifiedType = FullType.unspecified,
  }) sync* {
    yield r'saleId';
    yield serializers.serialize(
      object.saleId,
      specifiedType: const FullType(String),
    );
    yield r'receiptId';
    yield serializers.serialize(
      object.receiptId,
      specifiedType: const FullType(String),
    );
    yield r'orderId';
    yield serializers.serialize(
      object.orderId,
      specifiedType: const FullType(String),
    );
    yield r'orderNumber';
    yield serializers.serialize(
      object.orderNumber,
      specifiedType: const FullType(String),
    );
    yield r'businessDate';
    yield serializers.serialize(
      object.businessDate,
      specifiedType: const FullType(Date),
    );
    yield r'totalSen';
    yield serializers.serialize(
      object.totalSen,
      specifiedType: const FullType(int),
    );
    yield r'tenderedSen';
    yield serializers.serialize(
      object.tenderedSen,
      specifiedType: const FullType(int),
    );
    yield r'changeSen';
    yield serializers.serialize(
      object.changeSen,
      specifiedType: const FullType(int),
    );
    yield r'status';
    yield serializers.serialize(
      object.status,
      specifiedType: const FullType(SaleResponseDtoStatusEnum),
    );
    yield r'lines';
    yield serializers.serialize(
      object.lines,
      specifiedType: const FullType(BuiltList, [FullType(SaleReceiptLineResponseDto)]),
    );
  }

  @override
  Object serialize(
    Serializers serializers,
    SaleResponseDto object, {
    FullType specifiedType = FullType.unspecified,
  }) {
    return _serializeProperties(serializers, object, specifiedType: specifiedType).toList();
  }

  void _deserializeProperties(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
    required List<Object?> serializedList,
    required SaleResponseDtoBuilder result,
    required List<Object?> unhandled,
  }) {
    for (var i = 0; i < serializedList.length; i += 2) {
      final key = serializedList[i] as String;
      final value = serializedList[i + 1];
      switch (key) {
        case r'saleId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.saleId = valueDes;
          break;
        case r'receiptId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.receiptId = valueDes;
          break;
        case r'orderId':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.orderId = valueDes;
          break;
        case r'orderNumber':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(String),
          ) as String;
          result.orderNumber = valueDes;
          break;
        case r'businessDate':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(Date),
          ) as Date;
          result.businessDate = valueDes;
          break;
        case r'totalSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.totalSen = valueDes;
          break;
        case r'tenderedSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.tenderedSen = valueDes;
          break;
        case r'changeSen':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(int),
          ) as int;
          result.changeSen = valueDes;
          break;
        case r'status':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(SaleResponseDtoStatusEnum),
          ) as SaleResponseDtoStatusEnum;
          result.status = valueDes;
          break;
        case r'lines':
          final valueDes = serializers.deserialize(
            value,
            specifiedType: const FullType(BuiltList, [FullType(SaleReceiptLineResponseDto)]),
          ) as BuiltList<SaleReceiptLineResponseDto>;
          result.lines.replace(valueDes);
          break;
        default:
          unhandled.add(key);
          unhandled.add(value);
          break;
      }
    }
  }

  @override
  SaleResponseDto deserialize(
    Serializers serializers,
    Object serialized, {
    FullType specifiedType = FullType.unspecified,
  }) {
    final result = SaleResponseDtoBuilder();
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

class SaleResponseDtoStatusEnum extends EnumClass {

  @BuiltValueEnumConst(wireName: r'paid')
  static const SaleResponseDtoStatusEnum paid = _$saleResponseDtoStatusEnum_paid;

  static Serializer<SaleResponseDtoStatusEnum> get serializer => _$saleResponseDtoStatusEnumSerializer;

  const SaleResponseDtoStatusEnum._(String name): super(name);

  static BuiltSet<SaleResponseDtoStatusEnum> get values => _$saleResponseDtoStatusEnumValues;
  static SaleResponseDtoStatusEnum valueOf(String name) => _$saleResponseDtoStatusEnumValueOf(name);
}
