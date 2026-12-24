// Explicit native loopback fixture only. No real money.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register.dart';
import 'package:tauke_merchant/register_api.dart';

import '../test/register_test.dart' show FakeJournal;

void main() {
  test(
    'mobile observes separate manager release and blocks a stale POST',
    () async {
      String token(String role) =>
          File("${Platform.environment['SITE_A']}/$role.token")
              .readAsStringSync()
              .trim();
      final journal = FakeJournal();
      final api = MerchantApi(Installation.a);
      final till = Register(api, journal);
      addTearDown(till.dispose);
      await till.open();
      await till.signIn(token('cashier'));
      till.selectShift();
      await till.prepare();
      expect(till.view, TillView.handover);
      final a = journal.record!.attempt;
      final dio = Dio(
        BaseOptions(
          baseUrl: Installation.a.origin,
          headers: {'Authorization': 'Bearer ${token("manager")}'},
        ),
      );
      addTearDown(() => dio.close(force: true));
      final path = '/api/v1/cash/intents/${a.checkoutId}';
      final found = await dio.get(path);
      expect(found.data['state'], 'prepared');
      final result = await dio.post(
        '$path/release',
        data: {
          'installationId': 'a',
          'revision': found.data['revision'],
          'cashCollected': false,
          'reason': 'Synthetic drawer checked',
        },
      );
      expect(result.data['state'], 'released');
      await expectLater(api.post(a), throwsA(Failure.conflict));
      till.signOut();
      await till.signIn(token('cashier'));
      // A prompt was visible, so release alone cannot prove no handover.
      expect(till.view, TillView.checking);
      expect(journal.record!.marker, CheckoutMarker.conflict);
      expect(till.canResend, isFalse);
    },
  );
}
