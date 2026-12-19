//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//

// ignore_for_file: unused_import

import 'package:one_of_serializer/any_of_serializer.dart';
import 'package:one_of_serializer/one_of_serializer.dart';
import 'package:built_collection/built_collection.dart';
import 'package:built_value/json_object.dart';
import 'package:built_value/serializer.dart';
import 'package:built_value/standard_json_plugin.dart';
import 'package:built_value/iso_8601_date_time_serializer.dart';
import 'package:taukei_api_client/src/date_serializer.dart';
import 'package:taukei_api_client/src/model/date.dart';

import 'package:taukei_api_client/src/model/api_error_dto.dart';
import 'package:taukei_api_client/src/model/cash_payment_dto.dart';
import 'package:taukei_api_client/src/model/create_sale_dto.dart';
import 'package:taukei_api_client/src/model/sale_item_dto.dart';
import 'package:taukei_api_client/src/model/sale_modifier_response_dto.dart';
import 'package:taukei_api_client/src/model/sale_receipt_line_response_dto.dart';
import 'package:taukei_api_client/src/model/sale_response_dto.dart';

part 'serializers.g.dart';

@SerializersFor([
  ApiErrorDto,
  CashPaymentDto,
  CreateSaleDto,
  SaleItemDto,
  SaleModifierResponseDto,
  SaleReceiptLineResponseDto,
  SaleResponseDto,
])
Serializers serializers = (_$serializers.toBuilder()
      ..add(const OneOfSerializer())
      ..add(const AnyOfSerializer())
      ..add(const DateSerializer())
      ..add(Iso8601DateTimeSerializer())
    ).build();

Serializers standardSerializers =
    (serializers.toBuilder()..addPlugin(StandardJsonPlugin())).build();
