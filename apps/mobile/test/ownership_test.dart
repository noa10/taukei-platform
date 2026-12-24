import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/main.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, FakeJournal, sampleReceipt;

void main() {
  testWidgets('late checkout GET leaves recovery to the new owner', (
    tester,
  ) async {
    final gate = Completer<void>();
    final journal = FakeJournal(RecordSlot(Attempt.begin(Installation.a), cashRecorded: true));
    final api = FakeApi(Installation.a)
      ..lookupResults.add(gate.future.then((_) => sampleReceipt()));
    final register = Register(api, journal);
    await tester.pumpWidget(MerchantApp(register: register));
    await tester.pumpAndSettle();
    final pending = register.signIn('token');
    await tester.pump();
    expect(api.lookups, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await pending;
    expect(journal.writes, 2); // Protective CAS and verified release.
    expect(register.receipt, isNull);
    final next = Register(api, journal);
    api.lookupResults.add(sampleReceipt());
    await next.open();
    await next.signIn('token');
    expect(next.view, TillView.paid);
    expect(api.posts, isEmpty);
    expect(tester.takeException(), isNull);
  });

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
