import 'package:dio/dio.dart';
import 'package:taukei_api_client/taukei_api_client.dart';

import 'checkout.dart';

/// Synthetic loopback targets only. Tokens live for this process and are
/// never part of the durable attempt, a URL or a diagnostic message.
class MerchantApi implements RegisterApi {
  MerchantApi(this.site, {TaukeiApiClient Function(String)? clientFactory})
    : _clientFactory =
          clientFactory ??
          ((origin) => TaukeiApiClient(basePathOverride: origin));
  final TaukeiApiClient Function(String) _clientFactory;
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
    late final TaukeiApiClient client;
    try {
      client = _clientFactory(site.origin);
    } catch (_) {
      throw Failure.access;
    }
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
    _revision = null;
    _preparedId = null;
    _token = null;
    _signingIn?.dio.close(force: true);
    _signingIn = null;
    _client?.dio.close(force: true);
    _client = null;
  }

  String? _revision;
  String? _preparedId;

  @override
  Future<void> verifyPrepared(Attempt attempt) async {
    if ((attempt.revision != null && attempt.revision != _revision) ||
        _preparedId != attempt.checkoutId ||
        _revision == null ||
        await _intent(attempt, false, expected: _revision) != 'prepared') {
      throw Failure.conflict;
    }
  }

  Future<String> _intent(Attempt a, bool prepare, {String? expected}) async {
    final client = _client;
    if (client == null || a.site != site) throw Failure.access;
    final response = await client.dio.request<Object?>(
      prepare ? '/api/v1/cash/intents' : '/api/v1/cash/intents/${a.checkoutId}',
      data: prepare ? a.body : null,
      options: Options(
        method: prepare ? 'POST' : 'GET',
        headers: {'Authorization': 'Bearer $_token', 'Idempotency-Key': a.key},
      ),
    );
    final d = response.data;
    if (client != _client) throw Failure.access;
    if (response.statusCode != (prepare ? 201 : 200)) throw Failure.uncertain;
    if (d is! Map<String, dynamic> ||
        d['checkoutId'] != a.checkoutId ||
        d['installationId'] != site.name ||
        d['shiftId'] != shiftId ||
        d['cashier'] != cashier ||
        d['tenderedSen'] != tendered ||
        !const ['prepared', 'released', 'committed'].contains(d['state'])) {
      throw Failure.conflict;
    }
    if (prepare) {
      final revision = d['revision'];
      if (revision is! String || revision.isEmpty) throw Failure.conflict;
      _revision = revision;
      _preparedId = a.checkoutId;
    } else if (expected != null && d['revision'] != expected) {
      throw Failure.conflict;
    }
    return d['state'] as String;
  }

  @override
  Future<String> prepareIntent(Attempt a) async {
    try {
      // A delayed prepare reply can arrive after a manager release.
      if (await _intent(a, true) != 'prepared') throw Failure.conflict;
      await verifyPrepared(a);
      return _revision!;
    } on DioException catch (e) {
      if (e.response?.statusCode == 201) throw Failure.conflict;
      throw _failure(e);
    }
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
        final status = result.statusCode;
        if (status != null && status >= 200 && status < 300) {
          // A positive but empty/invalid receipt response contradicts a missing
          // receipt. Preserve it as conflict evidence, not release authority.
          throw Failure.conflict;
        }
        throw Failure.uncertain;
      }
      return result.data!;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status != null && status >= 200 && status < 300) {
        throw Failure.conflict;
      }
      if (lookup && _failure(e) == Failure.missing) {
        try {
          final state = await _intent(
            attempt,
            false,
            expected: attempt.revision,
          );
          if (state == 'prepared') throw Failure.missing;
          if (state == 'released') throw Failure.released;
          // Committed without a receipt is contradictory, not resend authority.
          throw Failure.conflict;
        } on DioException catch (intentError) {
          if (intentError.response?.statusCode == 200 ||
              _failure(intentError) == Failure.conflict) {
            throw Failure.conflict;
          }
          throw Failure.uncertain;
        }
      }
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
