import 'package:dio/dio.dart';
import 'package:taukei_api_client/taukei_api_client.dart';

import 'checkout.dart';

/// Synthetic loopback targets only. Tokens live for this process and are
/// never part of the durable attempt, a URL or a diagnostic message.
class MerchantApi implements RegisterApi {
  MerchantApi(this.site);
  @override
  final Installation site;
  TaukeiApiClient? _client;
  TaukeiApiClient? _signingIn;

  @override
  Future<void> signIn(String bearer) async {
    signOut();
    if (bearer.isEmpty || bearer.contains(RegExp(r'\s'))) {
      throw Failure.access;
    }
    final client = TaukeiApiClient(basePathOverride: site.origin);
    _signingIn = client;
    client.dio.options
      ..followRedirects = false
      ..sendTimeout = const Duration(seconds: 5)
      ..receiveTimeout = const Duration(seconds: 8);
    try {
      final response = await client.dio.get<Map<String, dynamic>>(
        '/api/v1/auth/identity',
        options: Options(headers: {'Authorization': 'Bearer $bearer'}),
      );
      if (!identical(_signingIn, client)) throw Failure.access;
      final identity = response.data;
      if (response.statusCode != 200 ||
          identity == null ||
          identity['installationId'] != site.name ||
          identity['staffId'] != cashier ||
          identity['merchantId'] != merchant ||
          identity['outletId'] != outlet ||
          identity['role'] != 'cashier') {
        throw Failure.access;
      }
      client.setBearerAuth('staffSession', bearer);
      _client = client;
      _token = bearer;
    } on DioException catch (e) {
      throw _failure(e);
    } finally {
      if (identical(_signingIn, client)) {
        _signingIn = null;
        if (_client != client) client.dio.close(force: true);
      }
    }
  }

  String? _token;
  @override
  Future<void> verifyShift() async {
    final client = _client;
    if (client == null) throw Failure.access;
    final response = await client.dio.get<Map<String, dynamic>>(
      '/api/v1/cash/shift/$shiftId',
      options: Options(headers: {'Authorization': 'Bearer $_token'}),
    );
    final data = response.data;
    if (!identical(client, _client) ||
        response.statusCode != 200 ||
        data == null ||
        data['role'] != 'cashier' ||
        data['staffId'] != cashier ||
        data['shiftId'] != shiftId ||
        data['installationId'] != site.name ||
        data['merchantId'] != merchant ||
        data['outletId'] != outlet) {
      throw Failure.access;
    }
  }

  @override
  void signOut() {
    _token = null;
    _signingIn?.dio.close(force: true);
    _signingIn = null;
    _client?.dio.close(force: true);
    _client = null;
  }

  Failure _failure(DioException error) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    if (status == 401 || status == 403 || status == 421) return Failure.access;
    if (status == 404 && data is Map && data['code'] == 'CHECKOUT_NOT_FOUND') {
      return Failure.missing;
    }
    if (status == 409 || status == 422 || status == 400) {
      return Failure.conflict;
    }
    return Failure.uncertain;
  }

  Future<SaleResponseDto> _send(Attempt attempt, {required bool lookup}) async {
    if (_client == null || attempt.site != site) throw Failure.access;
    final api = _client!.getSalesApi();
    try {
      final result = lookup
          ? await api.salesControllerGetCheckout(checkoutId: attempt.checkoutId)
          : await api.salesControllerCreateSale(
              idempotencyKey: attempt.key,
              createSaleDto: standardSerializers.deserializeWith(
                CreateSaleDto.serializer,
                attempt.body,
              )!,
            );
      if (result.statusCode != (lookup ? 200 : 201) || result.data == null) {
        throw Failure.uncertain;
      }
      return result.data!;
    } on DioException catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<SaleResponseDto> post(Attempt attempt) =>
      _send(attempt, lookup: false);

  @override
  Future<SaleResponseDto> lookup(Attempt attempt) =>
      _send(attempt, lookup: true);
}
