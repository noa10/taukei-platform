import 'package:flutter/foundation.dart';
import 'package:taukei_api_client/taukei_api_client.dart';

import 'checkout.dart';

enum TillView {
  loading,
  signIn,
  shift,
  sale,
  handover,
  checking,
  paid,
  blocked,
}

class Register extends ChangeNotifier {
  Register(this.api, this.journal);

  final RegisterApi api;
  final Journal journal;
  TillView _view = TillView.loading;
  RecordSlot? _slot;
  // All register screens run in one UI isolate. SQLite CAS still guards
  // durable writes. Never persist a UI lock that could survive a crash.
  static final _active = <String>{};
  String? _owned;

  bool _claim() {
    final id = _slot!.attempt.checkoutId;
    if (_owned == id) return true; // POST followed by its own readback.
    if (!_active.add(id)) {
      api.signOut();
      _view = TillView.blocked;
      _note =
          'This checkout is open in another register. Do not take cash '
          'or give change again. Close the other register before retrying.';
      return false;
    }
    _owned = id;
    return true;
  }

  void _release() {
    if (_owned != null) _active.remove(_owned);
    _owned = null;
  }

  bool _busy = false;
  bool _disposed = false;
  bool _missing = false;
  // Retry authority belongs only to the session that created the attempt.
  // A journal read or a new sign-in cannot restore that authority.
  bool _resendAvailable = false;
  String? _note;

  TillView get view => _view;
  bool get busy => _busy;
  String? get note => _note;
  bool get hasHeldSale => _slot != null;
  SaleResponseDto? get receipt =>
      _view == TillView.paid ? _slot?.receipt : null;
  String? get checkoutId =>
      _view == TillView.checking ? _slot?.attempt.checkoutId : null;
  bool get canResend =>
      !_disposed &&
      _view == TillView.checking &&
      _resendAvailable &&
      _missing &&
      _slot?.reconcile == false &&
      _slot?.cashAcknowledged == true &&
      _slot?.marker != CheckoutMarker.conflict &&
      !_busy;

  Future<void> _run(Future<void> Function() task) async {
    if (_busy || _disposed) return;
    _busy = true;
    _note = null;
    notifyListeners();
    try {
      await task();
    } catch (_) {
      // Read/write failures (including compare-and-swap conflicts) never
      // unlock a new collection. Re-read durable state before any action.
      api.signOut();
      _view = TillView.blocked;
      _note =
          'Could not verify the saved checkout. Do not take cash again. '
          'Retry storage or ask a manager to reconcile this till.';
    } finally {
      if (_disposed || _view != TillView.paid) _release();
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> open() async {
    if (_view != TillView.loading && _view != TillView.blocked) return;
    await _run(() async {
      _resendAvailable = false;
      _slot = await journal.read();
      _view = TillView.signIn;
      if (_slot != null && _slot!.attempt.site != api.site) {
        _view = TillView.blocked;
        _note =
            'A checkout belongs to installation ${_slot!.attempt.site.name.toUpperCase()}. '
            'Return to that installation. Do not collect again.';
      }
    });
  }

  Future<void> signIn(String bearer) async {
    if (_view != TillView.signIn) return;
    await _run(() async {
      try {
        await api.signIn(bearer.trim());
        // An identity response may install a client after dispose signed out.
        if (_disposed) {
          api.signOut();
          return;
        }
      } catch (error) {
        api.signOut();
        _note = error == Failure.access
            ? 'Use the cashier token for this installation.'
            : 'Cannot verify the cashier. Check the connection and try again.';
        return;
      }
      _resendAvailable = false;
      var saved = await journal.read();
      if (_disposed) return;
      if (_slot?.lookupOnly == true && saved?.encode() != _slot!.encode()) {
        throw StateError('Checkout changed during sign-in');
      }
      if (saved != null && saved.lookupOnly && journal is UpgradeJournal) {
        saved = await (journal as UpgradeJournal).bindAfterSignIn(saved);
      }
      if (_disposed) return;
      _slot = saved;
      if (_slot == null) {
        _view = TillView.shift;
      } else if (_slot!.attempt.site != api.site) {
        throw StateError('Wrong installation');
      } else {
        await _resolve(post: false);
      }
    });
  }

  void signOut() {
    if (_busy || _view == TillView.blocked || _view == TillView.loading) return;
    _release();
    api.signOut();
    _view = TillView.signIn;
    _note = null;
    notifyListeners();
  }

  void selectShift() {
    if (_busy || _view != TillView.shift || _slot != null) return;
    _view = TillView.sale;
    notifyListeners();
  }

  Future<void> prepare() async {
    if (_view != TillView.sale || _slot != null) return;
    await _run(() async {
      try {
        await api.verifyShift();
      } catch (_) {
        api.signOut();
        _view = TillView.signIn;
        _note = 'Cannot verify an open cashier shift. Do not take cash.';
        return;
      }
      if (_disposed) return;
      final pending = RecordSlot(
        Attempt.begin(api.site),
        reconcile: true,
        marker: CheckoutMarker.handoverOpen,
      );
      await journal.replace(null, pending);
      if (_disposed) return;
      _slot = pending;
      try {
        final revision = await api.prepareIntent(pending.attempt);
        if (_disposed) return;
        final bound = RecordSlot(
          pending.attempt.bind(revision),
          reconcile: true,
          marker: CheckoutMarker.handoverOpen,
        );
        await journal.replace(pending, bound);
        _slot = bound;
      } catch (error) {
        if (error == Failure.conflict || error is FormatException) {
          final hold = RecordSlot(
            pending.attempt,
            reconcile: true,
            marker: CheckoutMarker.conflict,
          );
          await journal.replace(pending, hold);
          _slot = hold;
          _note = 'Conflicting preparation evidence. Do not take cash. Ask a manager.';
        } else {
          _note = 'Preparation uncertain. Do not take cash. Ask a manager.';
        }
        _view = TillView.checking;
        return;
      }
      if (_disposed) return;
      _view = TillView.handover;
    });
  }

  Future<void> collect() async {
    if (_view != TillView.handover || _slot == null) return;
    await _run(() async {
      if (!_claim()) return;
      // Another till may have put this checkout on hold during handover.
      final claimed = RecordSlot(
        _slot!.attempt,
        marker: CheckoutMarker.cashConfirmed,
      );
      await journal.replace(_slot, claimed);
      _slot = claimed;
      if (_disposed) return;
      _resendAvailable = true;
      await _resolve(post: true);
    });
  }

  Future<void> check() async {
    if (_view == TillView.checking) await _run(() => _resolve(post: false));
  }

  Future<void> resend() async {
    if (!canResend) return;
    await _run(() async {
      if (!_claim()) return;
      // Claim the retry atomically. Other instances must now use GET only.
      final claimed = RecordSlot(
        _slot!.attempt,
        reconcile: true,
        cashRecorded: _slot!.cashAcknowledged,
      );
      await journal.replace(_slot, claimed);
      if (_disposed) return;
      _slot = claimed;
      _resendAvailable = false;
      await _resolve(post: true);
    });
  }

  Future<void> _resolve({required bool post}) async {
    if (!_claim()) return;
    _view = TillView.checking;
    _missing = false;
    if (!_disposed) notifyListeners();
    if (_disposed) return;
    final held = _slot!;
    if (held.lookupOnly) {
      if (post || held.attempt.site != api.site) throw StateError('Lookup only');
      _note = 'Transport changed. Manager reconciliation required.';
      try {
        final sale = await api.lookup(held.attempt);
        if (_disposed) return;
        validateReceipt(sale);
        if (!_disposed && held.marker != CheckoutMarker.conflict &&
            (held.receipt == null || held.receipt == sale)) {
          _note = 'Receipt found for order #${sale.orderNumber}. Manager reconciliation required.';
        }
      } on Failure catch (error) {
        if (_disposed) return;
        if (error == Failure.access) {
          api.signOut();
          _view = TillView.signIn;
        }
      }
      return;
    }
    // A second process or restart invalidates the first prompt's claim.
    if (!post && _slot!.marker == null && !_slot!.cashAcknowledged) {
      // Preserve the original legacy bytes for manual reconciliation.
      _note = 'Earlier checkout has no cash confirmation. Ask a manager.';
      return;
    }
    if (!post && _slot!.marker == CheckoutMarker.handoverOpen) {
      final hold = RecordSlot(
        _slot!.attempt,
        receipt: _slot!.receipt,
        reconcile: _slot!.receipt == null,
        marker: CheckoutMarker.conflict,
      );
      await journal.replace(_slot, hold);
      _slot = hold;
      if (_disposed) return;
    }
    final pending = _slot!;
    if (pending.attempt.site != api.site || (post && pending.receipt != null)) {
      throw StateError('Invalid held checkout');
    }
    // Protect the gap between seeing receipt evidence and saving it. A
    // restarted process cannot assume an interrupted inspection was clean.
    final legacyInspection = !post && pending.marker == CheckoutMarker.awaitingCash;
    final inspecting = legacyInspection ||
        (pending.cashAcknowledged && pending.marker != CheckoutMarker.conflict);
    var disk = inspecting
        ? RecordSlot(
            pending.attempt,
            receipt: pending.receipt,
            cashRecorded: pending.cashAcknowledged,
            changeRecorded: pending.changeAcknowledged,
            reconcile: pending.receipt == null,
            marker: CheckoutMarker.conflict,
          )
        : pending;
    if (inspecting) {
      await journal.replace(pending, disk);
      _slot = disk;
      if (_disposed) return;
    }
    late final SaleResponseDto sale;
    try {
      // Revalidate after recording custody, before submitting a stale prompt.
      if (post) {
        try {
          await api.verifyPrepared(pending.attempt);
        } catch (_) {
          // No sale was sent. This is a custody hold, never resend authority.
          _resendAvailable = false;
          throw Failure.conflict;
        }
        if (_disposed) return;
        // Keep the protective marker through the sale response. A restart
        // before classifying that response must not discard possible conflict.
      }
      sale = post
          ? await api.post(pending.attempt)
          : await api.lookup(pending.attempt);
      // Even after disposal, validate evidence before releasing ownership.
      validateReceipt(sale);
      if (!post && pending.receipt != null && pending.receipt != sale) {
        throw Failure.conflict;
      }
    } catch (error) {
      // Older awaitingCash journals also covered visible handover prompts.
      // Manager release cannot prove that no cash changed hands. Keep the
      // inspection hold already written before the lookup.
      if (legacyInspection && error == Failure.released) {
        _note = 'Earlier handover may have started. Ask a manager to reconcile. Do not collect again.';
        return;
      }
      // Classified uncertainty, denied access or a miss without a receipt supplies no
      // contradictory receipt. A POST-side miss is not resend authority: only
      // the later verified GET branch can grant that. Unexpected errors,
      // malformed successes and release/conflict evidence keep the marker.
      final recoverable = error == Failure.uncertain ||
          error == Failure.access ||
          (error == Failure.missing && pending.receipt == null);
      if (inspecting && disk != pending && recoverable) {
        await journal.replace(disk, pending);
        disk = pending;
        _slot = pending;
      }
      if (!recoverable) {
        _resendAvailable = false;
        if (pending.marker != CheckoutMarker.conflict) {
          final hold = RecordSlot(
            pending.attempt,
            cashRecorded: pending.cashAcknowledged,
            changeRecorded: pending.changeAcknowledged,
            receipt: pending.receipt,
            reconcile: pending.receipt == null,
            marker: CheckoutMarker.conflict,
          );
          await journal.replace(disk, hold);
          _slot = hold;
        }
        _note = 'Ask a manager to reconcile this payment. Conflicting receipt evidence.';
      } else if (_disposed) {
        return;
      } else if (error == Failure.access) {
        api.signOut();
        _view = TillView.signIn;
        _note = 'Sign in again to check the original payment.';
      } else if (pending.receipt != null) {
        // Keep the original evidence for every later lookup, including restart.
        _note = error == Failure.uncertain
            ? 'Payment verification unavailable. Check again. Do not collect cash again.'
            : 'Ask a manager to reconcile this payment. The saved receipt could not be verified.';
      } else if (error == Failure.missing &&
          !post &&
          _resendAvailable &&
          !pending.reconcile) {
        _missing = true;
        _note = 'No receipt found yet. Check again or resend the saved request once.';
      } else if ((!post && error == Failure.missing) || pending.reconcile) {
        if (!pending.reconcile) {
          final hold = RecordSlot(
            pending.attempt,
            cashRecorded: pending.cashAcknowledged,
            changeRecorded: pending.changeAcknowledged,
            reconcile: true,
            marker: pending.marker == CheckoutMarker.awaitingCash
                ? pending.marker
                : null,
          );
          await journal.replace(disk, hold);
          _slot = hold;
        }
        _note = 'Ask a manager to reconcile this payment. Only a receipt lookup is allowed.';
      } else {
        _note =
            'No confirmed reply. Check the original payment when connected.';
      }
      return;
    }
    if (pending.marker == CheckoutMarker.awaitingCash) {
      // An unexpected positive readback before local cash confirmation is evidence,
      // but never permission to display Paid, hand over change or clear the slot.
      final hold = RecordSlot(
        pending.attempt,
        receipt: sale,
        marker: CheckoutMarker.conflict,
      );
      await journal.replace(disk, hold);
      _slot = hold;
      _resendAvailable = false;
      _missing = false;
      _note = 'A receipt exists before cash confirmation. Ask a manager to reconcile; do not take cash or give change.';
      return;
    }
    if (pending.marker == CheckoutMarker.conflict) {
      _note = 'Ask a manager to reconcile this payment. A later lookup cannot resolve conflicting evidence.';
      return;
    }
    // A valid POST response is evidence, never authority to display Paid.
    // Store it before the GET so a restart cannot discard a mismatch.
    _resendAvailable = false;
    if (pending.receipt == null) {
      final saved = RecordSlot(
        pending.attempt,
        receipt: sale,
        cashRecorded: pending.cashAcknowledged,
      );
      // The old owner must persist valid evidence even if its UI is gone.
      // A new owner can then compare the receipt, rather than accepting a
      // different reply as its first candidate.
      await journal.replace(disk, saved);
      _slot = saved;
      if (_disposed) return;
    }
    if (post) {
      if (_disposed) return;
      await _resolve(post: false);
      return;
    }
    if (pending.receipt != null) {
      // Reject a stale readback if a different register changed the evidence.
      await journal.replace(disk, pending);
      _slot = pending;
    }
    if (_disposed) return;
    _view = TillView.paid;
  }

  bool get changeGiven => _slot?.changeAcknowledged == true;

  Future<void> acknowledgeChange() async {
    if (_view != TillView.paid || receipt == null || changeGiven) return;
    await _run(() async {
      final saved = RecordSlot(
        _slot!.attempt,
        receipt: receipt,
        marker: CheckoutMarker.changeGiven,
        cashRecorded: _slot!.cashAcknowledged,
      );
      await journal.replace(_slot, saved);
      _slot = saved;
    });
  }

  Future<void> nextSale() async {
    if (_view != TillView.paid || receipt == null || !changeGiven) return;
    await _run(() async {
      await journal.replace(_slot, null);
      _slot = null;
      _view = TillView.sale;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    // An in-flight write still owns the slot until _run finishes.
    if (!_busy) _release();
    api.signOut();
    super.dispose();
  }
}
