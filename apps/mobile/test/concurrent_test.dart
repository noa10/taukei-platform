import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, FakeJournal, sampleReceipt;

class PausedJournal extends FakeJournal {
  PausedJournal(super.record);
  final committed = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> replace(RecordSlot? previous, RecordSlot? next) async {
    await super.replace(previous, next);
    if (!committed.isCompleted) {
      committed.complete();
      await resume.future;
    }
  }
}

void main() {
  for (final post in [true, false]) {
    test('late conflict after disposal stays held (post=$post)', () async {
      final gate = Completer<void>();
      final journal = FakeJournal();
      final api = FakeApi(Installation.a);
      if (post) {
        api.postResults.add(gate.future.then((_) => throw Failure.conflict));
      } else {
        api.postResults.add(sampleReceipt());
        api.lookupResults.add(
          gate.future.then((_) => sampleReceipt(totalSen: 1400)),
        );
      }
      final first = Register(api, journal);
      await first.open();
      await first.signIn('a');
      first.selectShift();
      await first.prepare();
      final pending = first.collect();
      await Future<void>.delayed(Duration.zero);
      expect(api.lookups.length, post ? 0 : 1);
      first.dispose();
      gate.complete();
      await pending;
      final saved = RecordSlot.decode(journal.record!.encode());
      expect(saved.marker, CheckoutMarker.conflict);
      expect(saved.receipt, post ? isNull : equals(sampleReceipt()));
      final recovery = FakeApi(Installation.a)
        ..lookupResults.add(sampleReceipt());
      final next = Register(recovery, FakeJournal(saved));
      addTearDown(next.dispose);
      await next.open();
      await next.signIn('b');
      expect(next.view, TillView.checking);
      expect(next.receipt, isNull);
      expect(recovery.posts, isEmpty);
    });
  }

  for (final saved in [true, false]) {
    test(
      'receipt write before UI resumes is exclusive (saved=$saved)',
      () async {
        final journal = PausedJournal(
          RecordSlot(
            Attempt.begin(Installation.a),
            cashRecorded: true,
            receipt: saved ? sampleReceipt() : null,
          ),
        );
        final first = Register(
          FakeApi(Installation.a)..lookupResults.add(sampleReceipt()),
          journal,
        );
        final api = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
        final second = Register(api, journal);
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        await first.open();
        final pending = first.signIn('a');
        await journal.committed.future;
        await second.open();
        await second.signIn('b');
        await second.nextSale();
        journal.resume.complete();
        await pending;
        expect(second.view, TillView.blocked);
        expect(api.lookups, isEmpty);
        expect(api.posts, isEmpty);
        expect(first.view, TillView.paid);
        expect(journal.record!.receipt, first.receipt);
      },
    );
  }

  for (final release in ['sign out', 'dispose', 'new sale']) {
    test('one live receipt display until $release', () async {
      final slot = RecordSlot(
        Attempt.begin(Installation.a),
        cashRecorded: true,
        receipt: sampleReceipt(),
      );
      final journal = FakeJournal(slot);
      final first = Register(
        FakeApi(Installation.a)..lookupResults.add(sampleReceipt()),
        journal,
      );
      final api = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
      final second = Register(api, journal);
      addTearDown(second.dispose);
      await first.open();
      await second.open();
      await Future.wait([first.signIn('a'), second.signIn('b')]);
      expect(first.view, TillView.paid);
      expect(second.view, TillView.blocked);
      expect(second.receipt, isNull);
      expect(api.lookups, isEmpty);
      expect(second.note, contains('another register'));
      if (release == 'sign out') first.signOut();
      if (release == 'new sale') {
        await first.nextSale();
        expect(first.view, TillView.paid);
        await first.acknowledgeChange();
        expect(RecordSlot.decode(journal.record!.encode()).marker, CheckoutMarker.changeGiven);
        await first.nextSale();
      }
      if (release == 'dispose') first.dispose();
      await second.open();
      await second.signIn('b');
      expect(
        second.view,
        release == 'new sale' ? TillView.shift : TillView.paid,
      );
      expect(api.posts, isEmpty);
      if (release != 'dispose') first.dispose();
    });
  }

  test(
    'a competing lookup cannot put an in-flight cash claim on hold',
    () async {
      final journal = FakeJournal();
      final gate = Completer<void>();
      final sending = FakeApi(Installation.a)
        ..postResults.add(gate.future.then((_) => sampleReceipt()))
        ..lookupResults.add(sampleReceipt());
      final first = Register(sending, journal);
      addTearDown(first.dispose);
      await first.open();
      await first.signIn('a');
      first.selectShift();
      await first.prepare();
      final pending = first.collect();
      await Future<void>.delayed(Duration.zero);
      expect(sending.posts, hasLength(1));
      final api = FakeApi(Installation.a)..lookupResults.add(Failure.missing);
      final second = Register(api, journal);
      addTearDown(second.dispose);
      await second.open();
      await second.signIn('b');
      gate.complete();
      await pending;
      expect(api.lookups, isEmpty);
      expect(second.view, TillView.blocked);
      expect(first.view, TillView.paid);
      expect(journal.record!.reconcile, isFalse);
    },
  );

  test(
    'disposal retains ownership until an outstanding POST finishes',
    () async {
      final journal = FakeJournal();
      final gate = Completer<void>();
      final api = FakeApi(Installation.a)
        ..postResults.add(gate.future.then((_) => sampleReceipt()));
      final first = Register(api, journal);
      await first.open();
      await first.signIn('a');
      first.selectShift();
      await first.prepare();
      final pending = first.collect();
      await Future<void>.delayed(Duration.zero);
      expect(api.posts, hasLength(1));
      first.dispose();
      final recovery = FakeApi(Installation.a)
        ..lookupResults.add(sampleReceipt());
      final next = Register(recovery, journal);
      addTearDown(next.dispose);
      await next.open();
      await next.signIn('b');
      expect(next.view, TillView.blocked);
      expect(recovery.lookups, isEmpty);
      gate.complete();
      await pending;
      expect(api.lookups, isEmpty);
      expect(journal.record!.receipt, isNotNull);
      await next.open();
      await next.signIn('b');
      expect(next.view, TillView.paid);
      expect(recovery.lookups, hasLength(1));
      expect(recovery.posts, isEmpty);
    },
  );
}
