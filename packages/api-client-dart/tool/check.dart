import 'package:taukei_api_client/taukei_api_client.dart';

void main() {
  final request = {
    'checkoutId': '71dc190f-1409-4457-a27f-7a9c486fd915',
    'shiftId': 'shift-synthetic-001',
    'items': [
      {
        'productId': 'nasi-lemak-ayam',
        'quantity': 1,
        'modifierIds': ['extra-ayam'],
      }
    ],
    'payment': {'method': 'cash', 'tenderedSen': 2000},
  };
  final sale = standardSerializers.deserializeWith(CreateSaleDto.serializer, request)!;
  final encoded = standardSerializers.serializeWith(CreateSaleDto.serializer, sale) as Map;
  if (encoded['checkoutId'] != request['checkoutId'] ||
      encoded['payment']['tenderedSen'] != 2000 ||
      encoded['items'].single['modifierIds'].single != 'extra-ayam') {
    throw StateError('Sale request failed the wire format check');
  }
}
