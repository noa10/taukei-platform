import 'dart:io';
import 'package:dio/dio.dart';
import 'package:taukei_api_client/taukei_api_client.dart';

String node(List<String> args) {
  final result = Process.runSync('node', args);
  if (result.exitCode != 0) throw StateError('Synthetic fixture setup failed');
  return result.stdout.toString().trim();
}

String uuid() => node(['-p', 'crypto.randomUUID()']);

Future<void> expectStatus(Future<Response> request, int expected, [String? code]) async {
  try {
    await request;
  } on DioException catch (error) {
    if (error.response?.statusCode == expected) {
      final problem = standardSerializers.deserializeWith(
          ApiErrorDto.serializer, error.response!.data)!;
      if (problem.statusCode != expected || problem.message.isEmpty ||
          problem.code.isEmpty || (code != null && problem.code != code)) {
        throw StateError('Unexpected API error body for $expected');
      }
      return;
    }
    throw StateError('Expected $expected, got ${error.response?.statusCode}');
  }
  throw StateError('Expected HTTP $expected, request succeeded');
}

Future<void> main() async {
  final checkoutId = uuid();
  final key = uuid();
  final receipts = <String>{};
  final tokens = {
    for (final site in ['a', 'b'])
      site: node(['scripts/site.mjs', site, 'token'])
  };
  CreateSaleDto body(int tendered) => standardSerializers.deserializeWith(
        CreateSaleDto.serializer,
        {
          'checkoutId': checkoutId,
          'shiftId': 'shift-synthetic-001',
          'items': [
            {
              'productId': 'nasi-lemak-ayam',
              'quantity': 1,
              'modifierIds': ['extra-ayam']
            }
          ],
          'payment': {'method': 'cash', 'tenderedSen': tendered}
        },
      )!;
  for (final site in tokens.keys) {
    SalesApi client(String? identity) {
      final override = Platform.environment['TAUKEI_PORT_${site.toUpperCase()}'];
      final port = override == null ? (site == 'a' ? 3101 : 3102) : int.parse(override);
      if (port < 1 || port > 65535) throw ArgumentError('Invalid test port');
      final sdk = TaukeiApiClient(basePathOverride: 'http://127.0.0.1:$port');
      if (identity != null) sdk.setBearerAuth('staffSession', tokens[identity]!);
      return sdk.getSalesApi();
    }

    final api = client(site);
    Future<Response<SaleResponseDto>> post(SalesApi target, String id, int cash) =>
        target.salesControllerCreateSale(idempotencyKey: id, createSaleDto: body(cash));
    for (final identity in [null, site == 'a' ? 'b' : 'a']) {
      await expectStatus(post(client(identity), key, 2000), 401);
    }
    await expectStatus(api.salesControllerGetCheckout(checkoutId: checkoutId), 404);
    final replies = await Future.wait([post(api, key, 2000), post(api, key, 2000)]);
    final sale = replies.first.data!;
    if (replies.any((reply) => reply.statusCode != 201 || reply.data != sale) ||
        sale.totalSen != 1500 || sale.changeSen != 500 || sale.tenderedSen != 2000 ||
        sale.receiptId.isEmpty || !receipts.add(sale.receiptId)) {
      throw StateError('Unexpected sale or duplicate receipt on $site');
    }
    await expectStatus(post(api, key, 3000), 409, 'IDEMPOTENCY_CONFLICT');
    await expectStatus(post(api, uuid(), 2000), 409, 'CHECKOUT_ALREADY_PAID');
    await expectStatus(client(site == 'a' ? 'b' : 'a')
        .salesControllerGetCheckout(checkoutId: checkoutId), 401);
    final recovered = await client(site).salesControllerGetCheckout(checkoutId: checkoutId);
    if (recovered.data != sale) throw StateError('Recovery mismatch on $site');
    stdout.writeln('$site Dart RM15 replay, conflicts, isolation and lookup passed');
  }
}
