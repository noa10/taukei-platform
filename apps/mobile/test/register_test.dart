import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:taukei_api_client/taukei_api_client.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register.dart';

const _saleId = '11111111-1111-4111-8111-111111111111';
const _receiptId = '22222222-2222-4222-8222-222222222222';
const _orderId = '33333333-3333-4333-8333-333333333333';
const _secondSaleId = '44444444-4444-4444-8444-444444444444';
const _secondReceiptId = '55555555-5555-4555-8555-555555555555';
const _secondOrderId = '66666666-6666-4666-8666-666666666666';

SaleResponseDto sampleReceipt({
  String saleId = _saleId,
  String receiptId = _receiptId,
  String orderId = _orderId,
  int totalSen = total,
  int tenderedSen = tendered,
  int changeSen = tendered - total,
  String productId = 'nasi-lemak-ayam',
  String modifierId = 'extra-ayam',
}) {
  final encoded = <String, dynamic>{
    'saleId': saleId,
    'receiptId': receiptId,
    'orderId': orderId,
    'orderNumber': '17',
    'businessDate': '2026-12-21',
    'totalSen': totalSen,
    'tenderedSen': tenderedSen,
    'changeSen': changeSen,
    'status': 'paid',
    'lines': [
      {
        'lineNumber': 1,
        'productId': productId,
        'name': 'Nasi Lemak Ayam',
        'quantity': 1,
        'unitPriceSen': total,
        'modifiers': [
          {'id': modifierId, 'name': 'Extra Ayam', 'priceSen': extraPrice},
        ],
        'lineTotalSen': total,
      },
    ],
  };
  return standardSerializers.deserializeWith(
    SaleResponseDto.serializer,
    encoded,
  ) as SaleResponseDto;
}

class FakeJournal implements Journal {
  FakeJournal([this.record]);

  RecordSlot? record;
  bool failRead = false;
  Completer<void>? readGate;
  bool failNextReplace = false;
  int failReplaceAt = 0;
  int reads = 0;
  int writes = 0;

  @override
  Future<RecordSlot?> read() async {
    reads += 1;
    if (readGate != null) await readGate!.future;
    if (failRead) throw StateError('simulated disk read failure');
    return record;
  }

  @override
  Future<void> replace(RecordSlot? previous, RecordSlot? next) async {
    writes += 1;
    if (failNextReplace || writes == failReplaceAt) {
      failNextReplace = false;
      throw StateError('simulated disk write failure');
    }
    if (previous?.encode() != record?.encode()) {
      throw StateError('simulated compare-and-swap conflict');
    }
    // Store an encoded copy, as the SQLite journal does.
    record = next;
  }
}

class FakeApi implements RegisterApi {
  @override
  Future<String> prepareIntent(Attempt attempt) async {
    if (prepareError != null) throw prepareError!;
    return 'revision-a';
  }

  @override
  Future<void> verifyPrepared(Attempt attempt) => prepareIntent(attempt);

  Object? prepareError;
  bool shiftOpen = true;
  @override
  Future<void> verifyShift() async {
    if (!shiftOpen) throw Failure.access;
  }

  FakeApi(this.site);

  @override
  final Installation site;
  final Queue<Object> postResults = Queue<Object>();
  final Queue<Object> lookupResults = Queue<Object>();
  final List<Attempt> posts = <Attempt>[];
  final List<Attempt> lookups = <Attempt>[];
  final List<String> signIns = <String>[];
  bool signedIn = false;
  int signOuts = 0;
  Object signInResult = true;
  void Function(Attempt attempt)? onPost;
  void Function(Attempt attempt)? onLookup;

  @override
  Future<void> signIn(String bearer) async {
    signIns.add(bearer);
    if (signInResult is Future<void>) await (signInResult as Future<void>);
    if (signInResult is Failure) throw signInResult as Failure;
    signedIn = true;
  }

  @override
  void signOut() {
    signedIn = false;
    signOuts += 1;
  }

  Future<SaleResponseDto> _take(Queue<Object> queue, String operation) async {
    if (queue.isEmpty) throw StateError('Unexpected $operation');
    final result = queue.removeFirst();
    if (result is Future<SaleResponseDto>) return result;
    if (result is SaleResponseDto) return result;
    throw result as Failure;
  }

  @override
  Future<SaleResponseDto> post(Attempt attempt) async {
    if (!signedIn) throw Failure.access;
    posts.add(attempt);
    onPost?.call(attempt);
    return _take(postResults, 'POST');
  }

  @override
  Future<SaleResponseDto> lookup(Attempt attempt) async {
    if (!signedIn) throw Failure.access;
    lookups.add(attempt);
    onLookup?.call(attempt);
    return _take(lookupResults, 'GET');
  }
}

Future<Register> _readyRegister({
  Installation site = Installation.a,
  FakeJournal? journal,
  FakeApi? api,
}) async {
  final register = Register(api ?? FakeApi(site), journal ?? FakeJournal());
  await register.open();
  await register.signIn('  test-cashier-token  ');
  register.selectShift();
  await register.prepare();
  return register;
}

void main() {
  for (final denied in [false, true]) {
    test('disposed held lookup leaves next session intact (denied=$denied)', () async {
      final held = RecordSlot(Attempt.begin(Installation.a), lookupOnly: true, cashRecorded: true);
      final journal = FakeJournal(held);
      final reply = Completer<SaleResponseDto>();
      final started = Completer<void>();
      final api = FakeApi(Installation.a)
        ..lookupResults.add(reply.future)
        ..onLookup = (_) => started.complete();
      final register = Register(api, journal);
      await register.open();
      final pending = register.signIn('first');
      await started.future;
      register.dispose();
      await api.signIn('second');
      if (denied) {
        reply.completeError(Failure.access);
      } else {
        reply.complete(sampleReceipt());
      }
      await pending;
      expect(api.signedIn, isTrue);
      expect(api.posts, isEmpty);
      expect(journal.writes, 0);
    });
  }

  for (final retry in [false, true]) {
    for (final malformed in <Object>[
      Failure.conflict, // MerchantApi's malformed-success classification.
      sampleReceipt(tenderedSen: 3000, changeSen: 1500),
    ]) {
      test('POST conflict survives failed hold write and cold receipt: $retry/$malformed', () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final till = await _readyRegister(journal: journal, api: api);
        if (retry) {
          api.postResults.add(Failure.uncertain);
          await till.collect();
          api.lookupResults.add(Failure.missing);
          await till.check();
          expect(till.canResend, isTrue);
        }
        api.postResults.add(malformed);
        api.onPost = (_) => journal.failNextReplace = true;
        if (retry) {
          await till.resend();
        } else {
          await till.collect();
        }
        expect(till.view, TillView.blocked);
        expect(api.posts, hasLength(retry ? 2 : 1));
        final persisted = RecordSlot.decode(journal.record!.encode());
        expect(persisted.marker, CheckoutMarker.conflict);
        expect(persisted.cashAcknowledged, isTrue);
        till.dispose();

        final coldJournal = FakeJournal(persisted);
        final recovery = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
        final cold = Register(recovery, coldJournal);
        addTearDown(cold.dispose);
        await cold.open();
        await cold.signIn('test');
        expect(cold.view, TillView.checking);
        expect(cold.receipt, isNull);
        expect(cold.canResend, isFalse);
        await cold.acknowledgeChange();
        await cold.nextSale();
        await cold.resend();
        expect(coldJournal.record!.encode(), persisted.encode());
        expect(recovery.posts, isEmpty);
      });
    }
  }

  test('cold cash-confirmed lookup miss persists hold against actual journal state', () async {
    final attempt = Attempt.begin(Installation.a).bind('original');
    final journal = FakeJournal(RecordSlot(attempt, marker: CheckoutMarker.cashConfirmed));
    final api = FakeApi(Installation.a)..lookupResults.add(Failure.missing);
    final till = Register(api, journal);
    addTearDown(till.dispose);
    await till.open();
    await till.signIn('test');
    expect(till.view, TillView.checking);
    expect(till.canResend, isFalse);
    final saved = RecordSlot.decode(journal.record!.encode());
    expect(saved.cashAcknowledged, isTrue);
    expect(saved.reconcile, isTrue);
    expect(saved.attempt.toJson(), attempt.toJson());
    expect(api.posts, isEmpty);
  });

  test('conflicting receipt survives failed write and matching cold read', () async {
    final journal = FakeJournal(RecordSlot(
      Attempt.begin(Installation.a).bind('original'),
      receipt: sampleReceipt(),
      cashRecorded: true,
    ))..failReplaceAt = 2;
    final api = FakeApi(Installation.a)
      ..lookupResults.add(sampleReceipt(receiptId: _secondReceiptId));
    final first = Register(api, journal);
    await first.open();
    await first.signIn('test');
    first.dispose();
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(journal.record!.cashAcknowledged, isTrue);
    final coldApi = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
    final cold = Register(coldApi, journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('test');
    expect(cold.view, TillView.checking);
    expect(cold.canResend, isFalse);
    expect(coldApi.posts, isEmpty);
  });

  test('failed receipt write leaves an inspection hold across restart', () async {
    final journal = FakeJournal(RecordSlot(
      Attempt.begin(Installation.a), marker: CheckoutMarker.awaitingCash,
    ))..failReplaceAt = 2;
    final api = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
    final first = Register(api, journal);
    await first.open();
    await first.signIn('test');
    first.dispose();
    expect(journal.record!.marker, CheckoutMarker.conflict);
    final next = FakeApi(Installation.a)..lookupResults.add(Failure.released);
    final cold = Register(next, journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('test');
    expect(cold.hasHeldSale, isTrue);
    expect(cold.canResend, isFalse);
    expect(next.posts, isEmpty);
  });

  test('unmarked legacy receipt cannot authorize change after restart', () async {
    final receipt = sampleReceipt();
    final journal = FakeJournal(RecordSlot(Attempt.begin(Installation.a), receipt: receipt));
    final api = FakeApi(Installation.a)..lookupResults.add(receipt);
    final cold = Register(api, journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('test');
    expect(cold.view, TillView.checking);
    expect(journal.writes, 0);
    expect(journal.record!.receipt!.receiptId, receipt.receiptId);
    expect(api.posts, isEmpty);
  });

  test('interrupted handover cannot clear after a manager release', () async {
    final journal = FakeJournal();
    final first = await _readyRegister(journal: journal);
    expect(first.view, TillView.handover);
    first.dispose();
    final api = FakeApi(Installation.a)..lookupResults.add(Failure.released);
    final cold = Register(api, journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('test');
    expect(cold.view, TillView.checking);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(cold.canResend, isFalse);
    expect(api.posts, isEmpty);
  });

  test('disposed release leaves the inspection hold in place', () async {
    final journal = FakeJournal(RecordSlot(Attempt.begin(Installation.a),
      marker: CheckoutMarker.awaitingCash));
    final gate = Completer<SaleResponseDto>();
    final api = FakeApi(Installation.a)..lookupResults.add(gate.future);
    final till = Register(api, journal);
    await till.open();
    final pending = till.signIn('test');
    await Future<void>.delayed(Duration.zero);
    expect(api.lookups, hasLength(1));
    till.dispose();
    gate.completeError(Failure.released);
    await pending;
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(journal.record!.cashAcknowledged, isFalse);
    expect(api.posts, isEmpty);
  });

  test('failed recheck then missing receipt cannot authorize resend', () async {
    final api = FakeApi(Installation.a);
    final journal = FakeJournal();
    final till = await _readyRegister(api: api, journal: journal);
    api.prepareError = Failure.uncertain;
    await till.collect();
    api.lookupResults.add(Failure.missing);
    await till.check();
    await till.resend();
    expect(till.canResend, isFalse);
    expect(journal.record!.cashAcknowledged, isTrue);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(api.posts, isEmpty);
  });

  test('release during handover preserves custody without posting', () async {
    final api = FakeApi(Installation.a);
    final journal = FakeJournal();
    final till = await _readyRegister(api: api, journal: journal);
    api.prepareError = Failure.conflict;
    await till.collect();
    expect(api.posts, isEmpty);
    expect(journal.record!.cashAcknowledged, isTrue);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(till.canResend, isFalse);
  });

  test('unexpected paid lookup before cash confirmation is held through reload and release', () async {
    final journal = FakeJournal(
      RecordSlot(
        Attempt.begin(Installation.a),
        marker: CheckoutMarker.awaitingCash,
      ),
    );
    final original = journal.record!.attempt;
    final api = FakeApi(Installation.a)..lookupResults.add(sampleReceipt());
    final till = Register(api, journal);
    await till.open();
    await till.signIn('test');
    expect(till.view, TillView.checking);
    expect(till.receipt, isNull);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(journal.record!.attempt, original);
    expect(till.canResend, isFalse);
    till.dispose();
    final nextApi = FakeApi(Installation.a)
      ..lookupResults.addAll([Failure.uncertain, Failure.released]);
    final cold = Register(nextApi, journal);
    addTearDown(cold.dispose);
    await cold.open();
    await cold.signIn('test');
    await cold.check();
    expect(cold.view, TillView.checking);
    expect(journal.record!.marker, CheckoutMarker.conflict);
    expect(cold.canResend, isFalse);
    await cold.resend();
    expect(nextApi.posts, isEmpty);
  });

  test(
    'definitive preparation conflict cannot be cleared by later release',
    () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)..prepareError = Failure.conflict;
      api.lookupResults.add(Failure.released);
      final till = await _readyRegister(journal: journal, api: api);
      addTearDown(till.dispose);
      expect(journal.record!.marker, CheckoutMarker.conflict);
      await till.check();
      expect(journal.record!.marker, CheckoutMarker.conflict);
      expect(till.view, TillView.checking);
      expect(till.canResend, isFalse);
      expect(api.posts, isEmpty);
    },
  );

  for (final marker in [
    CheckoutMarker.awaitingCash,
    CheckoutMarker.cashConfirmed,
    null,
  ]) {
    test('release cannot clear possible handover: $marker', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)..lookupResults.add(Failure.released);
      await journal.replace(
        null,
        RecordSlot(Attempt.begin(Installation.a), marker: marker),
      );
      final till = Register(api, journal);
      addTearDown(till.dispose);
      await till.open();
      await till.signIn('test');
      expect(journal.record, isNotNull);
      expect(till.hasHeldSale, isTrue);
      expect(till.canResend, isFalse);
      if (marker == CheckoutMarker.awaitingCash) {
        expect(journal.record!.marker, CheckoutMarker.conflict);
        expect(journal.record!.cashAcknowledged, isFalse);
        final restart = Register(
          FakeApi(Installation.a)..lookupResults.add(Failure.released), journal,
        );
        addTearDown(restart.dispose);
        await restart.open();
        await restart.signIn('test');
        expect(restart.hasHeldSale, isTrue);
        expect(restart.canResend, isFalse);
        expect(restart.receipt, isNull);
      }
      expect(api.posts, isEmpty);
    });
  }
  test('closed shift prevents handover and leaves no attempt', () async {
    final journal = FakeJournal();
    final api = FakeApi(Installation.a)..shiftOpen = false;
    final till = await _readyRegister(journal: journal, api: api);
    addTearDown(till.dispose);
    expect(till.view, TillView.signIn);
    expect(journal.record, isNull);
    expect(api.posts, isEmpty);
  });
  test(
    'cash claim invalidates a stale prepared hold before POST completes',
    () async {
      final journal = FakeJournal();
      final pending = Completer<SaleResponseDto>();
      final api = FakeApi(Installation.a)..postResults.add(pending.future);
      final till = await _readyRegister(journal: journal, api: api);
      final prepared = journal.record!;
      final sending = till.collect();
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        journal.replace(
          prepared,
          RecordSlot(prepared.attempt, reconcile: true),
        ),
        throwsStateError,
      );
      pending.complete(sampleReceipt());
      api.lookupResults.add(sampleReceipt());
      await sending;
      expect(api.posts, hasLength(1));
      expect(till.view, TillView.paid);
    },
  );

  for (final retry in [false, true]) {
    test('another register can block a stale POST (retry=$retry)', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)
        ..postResults.add(Failure.uncertain)
        ..lookupResults.add(Failure.missing);
      final till = await _readyRegister(journal: journal, api: api);
      if (retry) {
        await till.collect();
        await till.check();
        expect(till.canResend, isTrue);
      }
      final other = Register(
        FakeApi(Installation.a)..lookupResults.add(Failure.missing),
        journal,
      );
      await other.open();
      await other.signIn('test');
      expect(journal.record!.reconcile, isTrue);
      if (retry) {
        await till.resend();
      } else {
        await till.collect();
      }
      expect(till.view, TillView.blocked);
      expect(api.posts, hasLength(retry ? 1 : 0));
      expect(journal.record!.reconcile, isTrue);
    });
  }

  test(
    'cash prompt requires durable preparation and restart cannot submit',
    () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)..lookupResults.add(Failure.missing);
      final till = Register(api, journal);
      await till.open();
      await till.signIn('test');
      till.selectShift();
      await till.collect();
      expect(api.posts, isEmpty);
      expect(till.view, TillView.sale);
      await till.prepare();
      expect(till.view, TillView.handover);
      final id = journal.record!.attempt.checkoutId;
      till.dispose();
      final restored = Register(api, journal);
      await restored.open();
      await restored.signIn('test');
      await restored.collect();
      await restored.resend();
      expect(api.lookups.single.checkoutId, id);
      expect(api.posts, isEmpty);
      expect(restored.canResend, isFalse);
      expect(restored.view, TillView.checking);
    },
  );

  for (final result in [
    sampleReceipt(receiptId: _secondReceiptId),
    Failure.missing,
    Failure.uncertain,
  ]) {
    test(
      'valid POST held across restart on readback ${result.runtimeType} $result',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a)
          ..postResults.add(sampleReceipt())
          ..lookupResults.addAll([result, result, sampleReceipt()]);
        final till = await _readyRegister(journal: journal, api: api);
        await till.collect();
        expect(till.receipt, isNull);
        expect(api.lookups.single.checkoutId, api.posts.single.checkoutId);
        expect(journal.record!.receipt!.receiptId, _receiptId);
        till.dispose();
        final restored = Register(
          api,
          FakeJournal(RecordSlot.decode(journal.record!.encode())),
        );
        await restored.open();
        await restored.signIn('test');
        await restored.resend();
        await restored.nextSale();
        expect(restored.view, TillView.checking);
        expect(restored.canResend, isFalse);
        expect(restored.receipt, isNull);
        await restored.check();
        expect(
          restored.view,
          result == Failure.uncertain ? TillView.paid : TillView.checking,
        );
        expect(api.posts, hasLength(1));
      },
    );
  }

  test('disposal during journal read prevents recovery lookup', () async {
    final api = FakeApi(Installation.a);
    final journal = FakeJournal();
    final register = Register(api, journal);
    await register.open();
    journal.record = RecordSlot(Attempt.begin(Installation.a));
    journal.readGate = Completer<void>();
    final pending = register.signIn('token');
    await Future<void>.delayed(Duration.zero);
    expect(journal.reads, 2);
    register.dispose();
    journal.readGate!.complete();
    await pending;
    expect(api.signedIn, isFalse);
    expect(register.hasHeldSale, isFalse);
    expect(api.lookups, isEmpty);
    expect(api.posts, isEmpty);
  });

  test(
    'late sign-in after disposal releases the client without recovery',
    () async {
      final gate = Completer<void>();
      final api = FakeApi(Installation.a)..signInResult = gate.future;
      final journal = FakeJournal(RecordSlot(Attempt.begin(Installation.a)));
      final register = Register(api, journal);
      await register.open();
      final pending = register.signIn('token');
      expect(api.signIns, ['token']);
      register.dispose();
      gate.complete();
      await pending;
      expect(api.signedIn, isFalse);
      expect(journal.reads, 1);
      expect(api.lookups, isEmpty);
      expect(api.posts, isEmpty);
    },
  );

  group('durable attempt', () {
    test('persists checkout, key and body before the first POST', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a);
      final committed = Completer<SaleResponseDto>();
      api.postResults.add(committed.future);
      api.lookupResults.add(sampleReceipt());
      Attempt? sent;
      api.onPost = (attempt) {
        sent = attempt;
        expect(journal.record, isNotNull);
        expect(journal.record!.attempt.checkoutId, attempt.checkoutId);
        expect(journal.record!.attempt.key, attempt.key);
        expect(
          jsonEncode(journal.record!.attempt.body),
          jsonEncode(attempt.body),
        );
      };
      final register = await _readyRegister(journal: journal, api: api);

      expect(journal.record!.marker, CheckoutMarker.handoverOpen);
      expect(RecordSlot.decode(journal.record!.encode()).attempt.revision, 'revision-a');
      final pending = register.collect();
      await Future<void>.delayed(Duration.zero);

      expect(api.posts, hasLength(1));
      expect(sent, isNotNull);
      expect(
        RecordSlot.decode(journal.record!.encode()).marker,
        CheckoutMarker.conflict,
      );
      expect(journal.record!.cashAcknowledged, isTrue);
      expect(journal.record!.receipt, isNull);
      expect(register.view, TillView.checking);

      committed.complete(sampleReceipt());
      await pending;

      expect(register.view, TillView.paid);
      expect(register.receipt!.receiptId, _receiptId);
      expect(journal.record!.receipt!.receiptId, _receiptId);
      expect(api.posts, hasLength(1));
    });

    test('local save failure makes zero POSTs and locks the till', () async {
      final journal = FakeJournal()..failNextReplace = true;
      final api = FakeApi(Installation.a);
      final register = await _readyRegister(journal: journal, api: api);

      await register.collect();

      expect(api.posts, isEmpty);
      expect(api.lookups, isEmpty);
      expect(journal.record, isNull);
      expect(register.view, TillView.blocked);
      expect(register.hasHeldSale, isFalse);
      expect(register.receipt, isNull);
      expect(api.signOuts, 1);

      // A later reopen re-reads storage and returns to sign-in without a sale.
      await register.open();
      expect(register.view, TillView.signIn);
      expect(api.posts, isEmpty);
    });

    test(
      'double tap while the first POST is pending sends only once',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final committed = Completer<SaleResponseDto>();
        api.postResults.add(committed.future);
        api.lookupResults.add(sampleReceipt());
        final register = await _readyRegister(journal: journal, api: api);

        final first = register.collect();
        final second = register.collect();
        await Future<void>.delayed(Duration.zero);

        expect(api.posts, hasLength(1));
        expect(register.busy, isTrue);

        committed.complete(sampleReceipt());
        await Future.wait([first, second]);

        expect(api.posts, hasLength(1));
        expect(journal.writes, 7);
        expect(register.view, TillView.paid);
      },
    );

    test(
      'save failure after a valid receipt leaves an unclassified hold',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final receipt = sampleReceipt();
        api.postResults.add(receipt);
        api.onPost = (_) => journal.failNextReplace = true;
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();

        // The durable attempt was saved before POST; saving its receipt failed.
        expect(register.view, TillView.blocked);
        expect(api.posts, hasLength(1));
        expect(journal.record!.receipt, isNull);
        expect(journal.record!.attempt.checkoutId, api.posts.single.checkoutId);

        // No durable candidate exists. The same marker could mean that a
        // conflict write failed; a later GET cannot safely clear it.
        expect(journal.record!.marker, CheckoutMarker.conflict);
        expect(journal.record!.cashAcknowledged, isTrue);
        final restartedJournal = FakeJournal(
          RecordSlot.decode(journal.record!.encode()),
        );
        final restartedApi = FakeApi(Installation.a)
          ..lookupResults.add(receipt);
        final reopened = Register(restartedApi, restartedJournal);
        await reopened.open();
        await reopened.signIn('fresh-cashier-token');

        expect(reopened.view, TillView.checking);
        expect(reopened.receipt, isNull);
        expect(reopened.canResend, isFalse);
        expect(restartedJournal.record!.marker, CheckoutMarker.conflict);
        expect(restartedJournal.record!.cashAcknowledged, isTrue);
        expect(restartedApi.posts, isEmpty);
        expect(restartedApi.lookups, hasLength(1));
        expect(
          restartedApi.lookups.single.checkoutId,
          api.posts.single.checkoutId,
        );
      },
    );
  });

  group('lost replies and explicit retry', () {
    test(
      'no automatic second POST after timeout; typed 404 gates one resend',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final firstReceipt = sampleReceipt();
        final resentReceipt = sampleReceipt(
          saleId: _secondSaleId,
          receiptId: _secondReceiptId,
          orderId: _secondOrderId,
        );
        api.postResults
          ..add(Failure.uncertain)
          ..add(resentReceipt);
        api.lookupResults.addAll([Failure.missing, resentReceipt]);
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();
        final original = api.posts.single;

        expect(register.view, TillView.checking);
        expect(register.canResend, isFalse);
        expect(register.receipt, isNull);
        expect(api.posts, hasLength(1));
        expect(api.lookups, isEmpty);
        expect(journal.record!.receipt, isNull);
        expect(journal.record!.reconcile, isFalse);
        expect(register.note, contains('Check the original payment'));
        expect(firstReceipt.receiptId, isNot(resentReceipt.receiptId));

        // A blind resend is ignored until an authorized lookup proves absence.
        await register.resend();
        expect(api.posts, hasLength(1));
        expect(api.lookups, isEmpty);

        await register.check();
        expect(api.lookups, hasLength(1));
        expect(api.lookups.single.checkoutId, original.checkoutId);
        expect(register.canResend, isTrue);

        await register.resend();
        expect(api.posts, hasLength(2));
        expect(api.posts.last.checkoutId, original.checkoutId);
        expect(api.posts.last.key, original.key);
        expect(jsonEncode(api.posts.last.body), jsonEncode(original.body));
        expect(api.posts.last.site, original.site);
        expect(register.view, TillView.paid);
        expect(journal.record!.receipt!.receiptId, _secondReceiptId);
        expect(journal.record!.reconcile, isFalse);
      },
    );

    test('a POST-side 404 does not itself unlock explicit resend', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a);
      api.postResults.add(Failure.missing);
      final register = await _readyRegister(journal: journal, api: api);

      await register.collect();

      expect(register.view, TillView.checking);
      expect(register.canResend, isFalse);
      expect(register.note, contains('No confirmed reply'));
      expect(api.posts, hasLength(1));
      expect(api.lookups, isEmpty);
    });

    test(
      'recovering a committed receipt uses GET only and keeps original',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final original = sampleReceipt();
        api.postResults.add(Failure.uncertain);
        api.lookupResults.add(original);
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();
        expect(register.view, TillView.checking);
        expect(api.posts, hasLength(1));
        expect(api.lookups, isEmpty);

        await register.check();

        expect(register.view, TillView.paid);
        expect(register.receipt!.receiptId, original.receiptId);
        expect(api.posts, hasLength(1));
        expect(api.lookups, hasLength(1));
        expect(api.lookups.single.key, api.posts.single.key);
        expect(api.lookups.single.checkoutId, api.posts.single.checkoutId);
        expect(register.canResend, isFalse);
        expect(journal.record!.receipt!.receiptId, original.receiptId);
      },
    );

    test('a second missing lookup cannot authorize another resend', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)
        ..postResults.addAll([Failure.uncertain, Failure.uncertain])
        ..lookupResults.addAll([
          Failure.missing,
          Failure.missing,
          sampleReceipt(),
        ]);
      final till = await _readyRegister(journal: journal, api: api);
      addTearDown(till.dispose);
      await till.collect();
      await till.check();
      expect(till.canResend, isTrue);
      await till.resend();
      await till.check();
      expect(till.canResend, isFalse);
      expect(journal.record!.reconcile, isTrue);
      expect(
        RecordSlot.decode(journal.record!.encode()).cashAcknowledged,
        isTrue,
      );
      await till.resend();
      expect(api.posts, hasLength(2));
      expect(api.posts.last.key, api.posts.first.key);
      await till.check();
      expect(till.view, TillView.paid);
      await till.acknowledgeChange();
      final saved = RecordSlot.decode(journal.record!.encode());
      expect(saved.cashAcknowledged, isTrue);
      expect(saved.changeAcknowledged, isTrue);
    });

    test(
      'reauthentication cannot enable resend after an access failure',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a)
          ..postResults.add(Failure.uncertain)
          ..lookupResults.addAll([Failure.access, Failure.missing]);
        final till = await _readyRegister(journal: journal, api: api);
        addTearDown(till.dispose);
        await till.collect();
        await till.check();
        expect(till.view, TillView.signIn);
        await till.signIn('fresh-cashier-token');
        expect(till.canResend, isFalse);
        await till.resend();
        expect(api.posts, hasLength(1));
        expect(journal.record!.reconcile, isTrue);
      },
    );

    test('cold lookup miss holds the checkout without another POST', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)..postResults.add(Failure.uncertain);
      final first = await _readyRegister(journal: journal, api: api);
      await first.collect();
      final original = api.posts.single;
      first.dispose();

      final restored = FakeJournal(RecordSlot.decode(journal.record!.encode()));
      final fresh = FakeApi(Installation.a)
        ..lookupResults.addAll([
          Failure.missing,
          Failure.missing,
          sampleReceipt(),
        ]);
      final till = Register(fresh, restored);
      addTearDown(till.dispose);
      await till.open();
      await till.resend();
      expect(fresh.lookups, isEmpty);
      expect(fresh.posts, isEmpty);
      expect(till.canResend, isFalse);

      await till.signIn('fresh-cashier-token');
      expect(fresh.lookups.single.checkoutId, original.checkoutId);
      expect(fresh.posts, isEmpty);
      expect(till.canResend, isFalse);
      expect(restored.record!.reconcile, isTrue);
      expect(till.note, contains('manager'));
      await till.resend();
      await till.collect();
      await till.check();
      await till.resend();
      expect(fresh.posts, isEmpty);
      expect(restored.record!.attempt.key, original.key);
      await till.check();
      expect(fresh.posts, isEmpty);
      expect(till.view, TillView.paid);
      expect(restored.record!.receipt, isNotNull);
    });

    test('restart requires cashier sign-in and recovers with GET, not POST', () async {
      final journal = FakeJournal();
      final firstApi = FakeApi(Installation.a);
      final original = sampleReceipt();
      firstApi.postResults.add(Failure.uncertain);
      final first = await _readyRegister(journal: journal, api: firstApi);

      await first.collect();
      final saved = journal.record!;
      expect(saved.receipt, isNull);
      first.dispose();

      // Encode and decode the durable slot as a fresh installed process would.
      final persisted = RecordSlot.decode(saved.encode());
      final secondJournal = FakeJournal(persisted);
      final secondApi = FakeApi(Installation.a);
      secondApi.lookupResults.add(original);
      final second = Register(secondApi, secondJournal);

      await second.open();
      expect(second.view, TillView.signIn);
      expect(second.hasHeldSale, isTrue);
      expect(secondApi.signIns, isEmpty);
      expect(secondApi.posts, isEmpty);
      expect(secondApi.lookups, isEmpty);

      await second.signIn('fresh-cashier-token');

      expect(second.view, TillView.paid);
      expect(secondApi.signIns, ['fresh-cashier-token']);
      expect(secondApi.posts, isEmpty);
      expect(secondApi.lookups, hasLength(1));
      expect(secondApi.lookups.single.checkoutId, saved.attempt.checkoutId);
      expect(second.receipt!.receiptId, original.receiptId);
    });

    test(
      'access denial during lookup forces sign-in and resumes the same GET',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        final original = sampleReceipt();
        api.postResults.add(Failure.uncertain);
        api.lookupResults
          ..add(Failure.access)
          ..add(original);
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();
        await register.check();

        expect(register.view, TillView.signIn);
        expect(register.hasHeldSale, isTrue);
        expect(register.receipt, isNull);
        expect(api.signedIn, isFalse);
        expect(api.signOuts, 1);
        expect(api.posts, hasLength(1));
        expect(api.lookups, hasLength(1));
        expect(register.note, contains('Sign in again'));

        await register.signIn('replacement-token');

        expect(register.view, TillView.paid);
        expect(api.signIns, ['test-cashier-token', 'replacement-token']);
        expect(api.posts, hasLength(1));
        expect(api.lookups, hasLength(2));
        expect(api.lookups.last.checkoutId, api.lookups.first.checkoutId);
        expect(register.receipt!.receiptId, original.receiptId);
      },
    );
  });

  group('fail-closed recovery', () {
    test(
      'different installation is locked without API calls or replacement state',
      () async {
        final saved = RecordSlot(Attempt.begin(Installation.b));
        final journal = FakeJournal(saved);
        final api = FakeApi(Installation.a);
        final register = Register(api, journal);

        await register.open();

        expect(register.view, TillView.blocked);
        expect(register.hasHeldSale, isTrue);
        expect(register.note, contains('installation B'));
        expect(api.signIns, isEmpty);
        expect(api.posts, isEmpty);
        expect(api.lookups, isEmpty);
        expect(journal.record!.attempt.site, Installation.b);
        expect(journal.record!.attempt.checkoutId, saved.attempt.checkoutId);
        expect(journal.record!.attempt.key, saved.attempt.key);

        await register.signIn('ignored-token');
        register.selectShift();
        await register.collect();
        expect(register.view, TillView.blocked);
        expect(api.posts, isEmpty);
        expect(register.receipt, isNull);
      },
    );

    test('saved receipt requires an authenticated GET after sign-in', () async {
      final attempt = Attempt.begin(Installation.a);
      final original = sampleReceipt();
      final journal = FakeJournal(RecordSlot(attempt, receipt: original, cashRecorded: true));
      final api = FakeApi(Installation.a)..lookupResults.add(original);
      final register = Register(api, journal);

      await register.open();
      expect(register.view, TillView.signIn);
      expect(register.hasHeldSale, isTrue);
      expect(register.receipt, isNull);

      await register.signIn('returning-cashier-token');

      expect(register.view, TillView.paid);
      expect(register.receipt!.receiptId, original.receiptId);
      expect(api.posts, isEmpty);
      expect(api.lookups, hasLength(1));
      expect(journal.record!.attempt.checkoutId, attempt.checkoutId);
    });

    test('wrong cashier token does not open a held checkout', () async {
      final saved = RecordSlot(Attempt.begin(Installation.a));
      final journal = FakeJournal(saved);
      final api = FakeApi(Installation.a)..signInResult = Failure.access;
      final register = Register(api, journal);

      await register.open();
      await register.signIn('wrong-installation-token');

      expect(register.view, TillView.signIn);
      expect(register.hasHeldSale, isTrue);
      expect(register.receipt, isNull);
      expect(api.posts, isEmpty);
      expect(api.lookups, isEmpty);
      expect(api.signOuts, 1);
      expect(register.note, contains('Use the cashier token'));
      expect(journal.record!.receipt, isNull);
      expect(journal.record!.attempt.checkoutId, saved.attempt.checkoutId);
    });

    test('unreadable journal locks the till before sign-in', () async {
      final journal = FakeJournal()..failRead = true;
      final api = FakeApi(Installation.a);
      final register = Register(api, journal);

      await register.open();

      expect(register.view, TillView.blocked);
      expect(register.note, contains('Could not verify'));
      expect(api.posts, isEmpty);
      expect(api.lookups, isEmpty);
    });

    test(
      'uncertain lookup keeps the saved checkout and blocks resend',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        api.postResults.add(Failure.uncertain);
        api.lookupResults.add(Failure.uncertain);
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();
        await register.check();

        expect(register.view, TillView.checking);
        expect(register.canResend, isFalse);
        expect(register.note, contains('No confirmed reply'));
        expect(api.posts, hasLength(1));
        expect(api.lookups, hasLength(1));
        expect(journal.record!.receipt, isNull);
        expect(journal.record!.reconcile, isFalse);
      },
    );

    test(
      'typed conflict or malformed receipt enters manual reconciliation hold',
      () async {
        for (final bad in <Object>[
          Failure.conflict,
          sampleReceipt(totalSen: 1400),
          sampleReceipt(changeSen: 600),
        ]) {
          final journal = FakeJournal();
          final api = FakeApi(Installation.a);
          api.postResults.add(Failure.uncertain);
          api.lookupResults.add(bad);
          final register = await _readyRegister(journal: journal, api: api);

          await register.collect();
          await register.check();

          expect(register.view, TillView.checking);
          expect(register.receipt, isNull);
          expect(register.canResend, isFalse);
          expect(register.note, contains('Ask a manager'));
          expect(journal.record!.reconcile, isTrue);
          expect(journal.record!.receipt, isNull);
          expect(api.posts, hasLength(1));

          await register.resend();
          expect(api.posts, hasLength(1));
        }
      },
    );

    test(
      'mismatched receipt on the first POST is not stored or shown',
      () async {
        final journal = FakeJournal();
        final api = FakeApi(Installation.a);
        api.postResults.add(sampleReceipt(tenderedSen: 3000, changeSen: 1500));
        final register = await _readyRegister(journal: journal, api: api);

        await register.collect();

        expect(register.view, TillView.checking);
        expect(register.hasHeldSale, isTrue);
        expect(register.receipt, isNull);
        expect(register.note, contains('Ask a manager'));
        expect(journal.record!.receipt, isNull);
        expect(journal.record!.reconcile, isTrue);
        expect(api.posts, hasLength(1));
        expect(api.lookups, isEmpty);
      },
    );

    test(
      'interrupted POST stays held across two successful receipt reads',
      () async {
        final journal = FakeJournal();
        final pending = Completer<SaleResponseDto>();
        final api = FakeApi(Installation.a)..postResults.add(pending.future);
        final till = await _readyRegister(journal: journal, api: api);
        final sending = till.collect();
        await Future<void>.delayed(Duration.zero);
        expect(api.posts, hasLength(1));
        expect(journal.record!.marker, CheckoutMarker.conflict);

        // Freeze the bytes seen by the next process before any response is classified.
        final disk = journal.record!.encode();
        till.dispose();
        pending.completeError(Failure.uncertain);
        await sending;

        var saved = disk;
        for (var restart = 0; restart < 2; restart++) {
          final reopened = FakeJournal(RecordSlot.decode(saved));
          final reader = FakeApi(Installation.a)
            ..lookupResults.add(sampleReceipt());
          final next = Register(reader, reopened);
          await next.open();
          await next.signIn('fresh-token');
          await next.resend();
          await next.acknowledgeChange();
          expect(reader.lookups.single.checkoutId, api.posts.single.checkoutId);
          expect(reader.lookups.single.key, api.posts.single.key);
          expect(reader.posts, isEmpty);
          expect(next.view, TillView.checking);
          expect(next.note, contains('Ask a manager'));
          expect(next.canResend, isFalse);
          expect(next.changeGiven, isFalse);
          expect(next.receipt, isNull);
          expect(reopened.record!.encode(), disk);
          saved = reopened.record!.encode();
          next.dispose();
        }
      },
    );

    test('a restored conflict stays held even after a valid lookup', () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a);
      api.postResults.add(Failure.uncertain);
      api.lookupResults.add(Failure.conflict);
      final register = await _readyRegister(journal: journal, api: api);
      await register.collect();
      await register.check();
      expect(journal.record!.reconcile, isTrue);

      final persisted = RecordSlot.decode(journal.record!.encode());
      final restartedJournal = FakeJournal(persisted);
      final restartedApi = FakeApi(Installation.a);
      restartedApi.lookupResults.add(sampleReceipt());
      final restarted = Register(restartedApi, restartedJournal);
      await restarted.open();
      await restarted.signIn('fresh-token');

      expect(restarted.view, TillView.checking);
      expect(restarted.canResend, isFalse);
      expect(restarted.receipt, isNull);
      expect(restarted.note, contains('Ask a manager'));
      expect(restartedApi.posts, isEmpty);
      expect(restartedApi.lookups, hasLength(1));
      expect(restartedJournal.record!.reconcile, isTrue);
    });
  });
}
