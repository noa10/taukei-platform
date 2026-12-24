import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taukei_api_client/taukei_api_client.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register_api.dart';

void main() {
  for (final candidate in <Object?>[
    'prepared',
    'released',
    'committed',
    'unknown',
    null,
    7,
  ]) {
    test('typed checkout miss plus intent $candidate', () async {
      final attempt = Attempt.begin(Installation.a);
      final requests = <String>[];
      final api = MerchantApi(
        Installation.a,
        clientFactory: (origin) {
          final dio = Dio(BaseOptions(baseUrl: origin));
          dio.interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests.add('${options.method} ${options.path}');
                void respond(Object? data, int status) {
                  final response = Response<Object?>(
                    requestOptions: options,
                    data: data,
                    statusCode: status,
                  );
                  if (status >= 400) {
                    handler.reject(
                      DioException.badResponse(
                        statusCode: status,
                        requestOptions: options,
                        response: response,
                      ),
                    );
                  } else {
                    handler.resolve(response);
                  }
                }

                if (options.path.endsWith('/auth/identity')) {
                  respond({
                    'installationId': 'a',
                    'staffId': cashier,
                    'merchantId': merchant,
                    'outletId': outlet,
                    'role': 'cashier',
                  }, 200);
                } else if (options.path.contains('/checkouts/')) {
                  respond({'code': 'CHECKOUT_NOT_FOUND'}, 404);
                } else if (options.path.contains('/cash/intents/')) {
                  respond({
                    'checkoutId': attempt.checkoutId,
                    'installationId': 'a',
                    'shiftId': shiftId,
                    'cashier': cashier,
                    'tenderedSen': tendered,
                    'state': candidate,
                  }, 200);
                } else {
                  handler.reject(DioException(requestOptions: options));
                }
              },
            ),
          );
          return TaukeiApiClient(dio: dio);
        },
      );
      addTearDown(api.signOut);
      await api.signIn('test-cashier-token');
      await expectLater(
        api.lookup(attempt),
        throwsA(
          candidate == 'prepared'
              ? Failure.missing
              : candidate == 'released'
              ? Failure.released
              : Failure.conflict,
        ),
      );
      expect(requests.where((r) => r.startsWith('POST')), isEmpty);
    });
  }
}
