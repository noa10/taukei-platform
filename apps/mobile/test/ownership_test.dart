import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/main.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, FakeJournal;

void main() {
  testWidgets('removing the app during sign-in releases the late session', (
    tester,
  ) async {
    final gate = Completer<void>();
    final api = FakeApi(Installation.a)..signInResult = gate.future;
    final journal = FakeJournal();
    final register = Register(api, journal);
    await tester.pumpWidget(MerchantApp(register: register));
    await tester.pumpAndSettle();
    final pending = register.signIn('token');
    expect(api.signIns, ['token']);
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await pending;
    expect(api.signedIn, isFalse);
    expect(journal.reads, 1);
    expect(tester.takeException(), isNull);
  });
}
