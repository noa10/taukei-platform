import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taukei_api_client/taukei_api_client.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register_api.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeJournal;

void main() {
  test('delayed preparation requires a fresh matching intent before handover', () async {
    final attempt = Attempt.begin(Installation.a);
    final requests = <String>[];
    var state = 'released';
    var revision = 'revision-a';
    final api = MerchantApi(Installation.a, clientFactory: (origin) {
      final dio = Dio(BaseOptions(baseUrl: origin));
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests.add('${options.method} ${options.path}');
        if (state == 'missing') {
          handler.resolve(Response<Object?>(requestOptions: options, statusCode: 404));
          return;
        }
        if (options.path.endsWith('/sales')) {
          handler.resolve(Response<Object?>(requestOptions: options, statusCode: 201));
          return;
        }
        final preparing = options.method == 'POST';
        handler.resolve(Response<Object?>(
          requestOptions: options,
          statusCode: preparing ? 201 : 200,
          data: options.path.endsWith('/auth/identity')
              ? {'installationId':'a','staffId':cashier,'merchantId':merchant,
                 'outletId':outlet,'role':'cashier'}
              : {'checkoutId':attempt.checkoutId,'installationId':'a',
                 'shiftId':shiftId,'cashier':cashier,'tenderedSen':tendered,
                 'revision':revision,'state':preparing ? 'prepared' : state},
        ));
      }));
      return TaukeiApiClient(dio: dio);
    });
    addTearDown(api.signOut);
    await api.signIn('test-cashier-token');
    await expectLater(api.prepareIntent(attempt), throwsA(Failure.conflict));
    expect(requests, [
      'GET /api/v1/auth/identity',
      'POST /api/v1/cash/intents',
      'GET /api/v1/cash/intents/${attempt.checkoutId}',
    ]);
    state = 'prepared';
    await api.prepareIntent(attempt);
    requests.clear();
    revision = 'revision-b';
    await expectLater(api.verifyPrepared(attempt), throwsA(Failure.conflict));
    expect(requests, ['GET /api/v1/cash/intents/${attempt.checkoutId}']);
    state = 'missing';
    requests.clear();
    await expectLater(api.verifyPrepared(attempt), throwsA(Failure.uncertain));
    expect(requests, ['GET /api/v1/cash/intents/${attempt.checkoutId}']);
    state = 'prepared';
    await expectLater(api.post(attempt), throwsA(Failure.conflict));
  });

  test('HTTP 200 null receipt latches pre-cash conflict through release after restart', () async {
    final attempt = Attempt.begin(Installation.a);
    final journal = FakeJournal(
      RecordSlot(attempt, marker: CheckoutMarker.awaitingCash),
    );
    final requests = <String>[];
    MerchantApi mockApi({required bool released}) => MerchantApi(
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
                if (released) {
                  respond({'code': 'CHECKOUT_NOT_FOUND'}, 404);
                } else {
                  respond(null, 200);
                }
              } else if (options.path.contains('/cash/intents/')) {
                respond({
                  'checkoutId': attempt.checkoutId,
                  'installationId': 'a',
                  'shiftId': shiftId,
                  'cashier': cashier,
                  'tenderedSen': tendered,
                  'state': 'released',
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
    final till = Register(mockApi(released: false), journal);
    await till.open();
    await till.signIn('synthetic-token');
    expect(till.view, TillView.checking);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(till.canResend, isFalse);
    till.dispose();
    final cold = Register(mockApi(released: true), journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('synthetic-token');
    expect(cold.view, TillView.checking);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(cold.canResend, isFalse);
    expect(requests.where((r) => r.startsWith('POST')), isEmpty);
  });

  for (final candidate in <Object?>[
    'http409',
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
                  if (candidate == 'http409') {
                    respond({'code': 'IDEMPOTENCY_CONFLICT'}, 409);
                    return;
                  }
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
