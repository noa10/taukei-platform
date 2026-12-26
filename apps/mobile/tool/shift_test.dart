import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/device.dart';
import 'package:tauke_merchant/register.dart';
import 'package:tauke_merchant/register_api.dart';

import '../test/register_test.dart' show FakeJournal;

void main() {
  test('synthetic mTLS Table 5 counter and change acknowledgement', () async {
    final dir = Directory(Platform.environment['SHIFT_FIXTURE']!);
    final till = Register(
      MerchantApi(
        Installation.a,
        clientFactory: (_) => enrolledClient(Installation.a, dir),
      ),
      FakeJournal(),
    );
    addTearDown(till.dispose);
    await till.open();
    await till.signIn(
      File('${dir.path}/cashier.token').readAsStringSync().trim(),
    );
    till.selectShift();
    await till.prepare();
    expect(till.view, TillView.handover);
    await till.collect();
    expect(till.view, TillView.paid);
    expect(till.receipt, isNotNull);
    final receipt = till.receipt!.receiptId;
    expect(till.changeGiven, isFalse);
    await till.acknowledgeChange();
    expect(till.changeGiven, isTrue);
    await File('${dir.path}/receipt').writeAsString(receipt, flush: true);
  });
}
