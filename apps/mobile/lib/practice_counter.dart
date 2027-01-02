import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'opening.dart';
import 'station.dart';

const practiceEnabled =
    String.fromEnvironment('TAUKEI_CASH_LAB') == 'synthetic';

String decimal(int sen) =>
    '${sen ~/ 100}.${(sen % 100).toString().padLeft(2, '0')}';
String money(int sen) => 'RM ${decimal(sen)}';

class _Line {
  _Line(this.product);
  final MenuProduct product;
  int quantity = 1;
  final selected = <String>{};
  Iterable<MenuOption> get options =>
      product.options.where((o) => selected.contains(o.id));
  bool matches(dynamic raw) {
    if (raw is! Map ||
        raw['id'] != product.item.id ||
        raw['name'] != product.item.name ||
        raw['quantity'] is! int ||
        raw['quantity'] != quantity ||
        raw['priceSen'] is! int ||
        raw['priceSen'] != product.item.price ||
        raw['lineSen'] is! int ||
        raw['lineSen'] != subtotal) {
      return false;
    }
    final mods = raw['modifiers'];
    final remaining = {for (final o in options) o.id: o};
    if (mods is! List || mods.length != selected.length) return false;
    for (final m in mods) {
      if (m is! Map) return false;
      final o = remaining.remove(m['id']);
      if (o == null ||
          m['name'] != o.name ||
          m['priceSen'] is! int ||
          m['priceSen'] != o.price) {
        return false;
      }
    }
    return remaining.isEmpty;
  }

  int get subtotal =>
      quantity *
      options.fold<int>(product.item.price, (sum, o) => sum + o.price);
  Map<String, dynamic> get request => {
    'productId': product.item.id,
    'quantity': quantity,
    'modifiers': selected.toList(),
  };
}

const _pendingTable =
    'CREATE TABLE pending(slot INTEGER PRIMARY KEY CHECK(slot=1), request TEXT NOT NULL, origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, total INTEGER NOT NULL, tender INTEGER NOT NULL)';
const _openingTableV1 =
    'CREATE TABLE pending_opening(slot INTEGER PRIMARY KEY CHECK(slot=1), origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, opening INTEGER NOT NULL)';
const _openingTable =
    'CREATE TABLE pending_opening(slot INTEGER PRIMARY KEY CHECK(slot=1), origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, opening INTEGER NOT NULL, attempt TEXT NOT NULL)';

/// Versioned practice journal. Upgrades are additive and run inside the
/// sqflite version transaction, so a failed migration leaves the previous
/// version and every pending sale or legacy opening row byte-for-byte intact.
Future<Database> openPracticeJournal() => openDatabase(
  'taukei-practice.db',
  version: 4,
  onCreate: (db, version) async {
    await db.execute(_pendingTable);
    await db.execute(_openingTable);
    await db.execute(openingIntentTable);
  },
  onUpgrade: (db, oldVersion, newVersion) async {
    if (oldVersion < 2) {
      await db.execute(_openingTableV1);
    }
    if (oldVersion < 3) {
      await db.execute(
        "ALTER TABLE pending_opening ADD COLUMN attempt TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 4) {
      await db.execute(openingIntentTable);
    }
  },
);

class PracticeCounter extends StatefulWidget {
  const PracticeCounter(
    this.station,
    this.staff,
    this.menu, {
    super.key,
    this.journal,
    this.now,
    this.isCurrent,
  });
  final DateTime Function()? now;
  final bool Function()? isCurrent;
  final Database? journal;
  final StationClient station;
  final String staff;
  final List<MenuProduct> menu;
  @override
  State<PracticeCounter> createState() => _CounterState();
}

class _CounterState extends State<PracticeCounter>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  final shift = TextEditingController();
  final opening = TextEditingController();
  bool showOpening = false;
  bool reconciling = false;
  bool legacyOpeningHold = false;
  bool openingChecked = false;
  bool openingScopeVerified = false;
  bool pendingRecoveryAllowed = false;
  bool pendingDetailsAuthorized = false;
  OpeningRecord? openingRecord;
  bool get current => mounted && (widget.isCurrent?.call() ?? true);
  bool get checkoutAllowed =>
      openingScopeVerified &&
      openingChecked &&
      (openingRecord?.enablesCheckout ?? false);
  final tender = TextEditingController();
  late List<MenuProduct> menu = widget.menu;
  final lines = <_Line>[];
  String? category;
  String message = '';
  String? quote;
  late DateTime expires;
  int total = 0;
  bool busy = true;
  bool ready = false;
  Map<String, Object?>? pending;
  PracticeReceipt? receipt;
  bool closed = false;
  bool confirming = false;
  late final database = widget.journal == null
      ? openPracticeJournal()
      : Future.value(widget.journal!);
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    shift.dispose();
    opening.dispose();
    tender.dispose();
    super.dispose();
  }

  Future<void> load() async {
    ready = false;
    openingChecked = false;
    openingScopeVerified = false;
    pendingRecoveryAllowed = false;
    pendingDetailsAuthorized = false;
    openingRecord = null;
    legacyOpeningHold = false;
    try {
      final db = await database;
      final records = await db.transaction(
        (txn) async => (
          await txn.query('pending'),
          await txn.query('pending_opening'),
          await txn.query('opening_intent'),
        ),
      );
      if (!current) return;
      final profile = widget.station.profile;
      pending = records.$1.singleOrNull;
      if (records.$1.length > 1) throw const FormatException('Invalid journal');
      if (records.$3.isNotEmpty) {
        final record = OpeningRecord.decode(records.$3.single['record']);
        if (record.origin != profile.origin.host ||
            record.scope.installationId != profile.installation) {
          message = 'Manager reconciliation required. Opening and checkout are blocked.';
          return;
        }
        openingRecord = record;
      }
      // A pending sale always has priority, but do not disclose its local
      // details before current authorization. A legacy unbound sale can
      // recover only through the authoritative receipt, never through locally
      // inferred actor/device identity.
      if (pending != null) {
        if (pending!['site'] != profile.installation ||
            pending!['origin'] != profile.origin.host ||
            pending!['shift'] is! String ||
            pending!['request'] is! String ||
            pending!['total'] is! int ||
            pending!['tender'] is! int ||
            (openingRecord != null &&
                pending!['shift'] != openingRecord!.intent.shiftId)) {
          message =
              'Manager reconciliation required. Pending records remain held.';
          return;
        }
        ready = await authorizePendingSale();
        return;
      }
      resetOpeningForm();
      if (records.$2.isNotEmpty) {
        legacyOpeningHold = true;
        ready = true;
        message = 'Legacy opening has no verified staff or device binding. Contact your manager. Do not retry or collect cash.';
        return;
      }
      if (openingRecord == null) {
        ready = true;
        return;
      }
      ready = true;
      // Restart and re-entry are lookup-only. Never repeat the opening or
      // manufacture a fence in response to a lost reply.
      await checkOpening(loadMenu: true);
    } catch (_) {
      message = 'Cannot check opening or pending sales. Contact your manager.';
    } finally {
      if (current) {
        setState(() => busy = false);
      }
    }
  }

  Future<bool> authorizePendingSale() async {
    final row = pending;
    pendingRecoveryAllowed = false;
    pendingDetailsAuthorized = false;
    if (row == null || !current) return false;
    try {
      final db = await database;
      final record = openingRecord;
      // The current durable rows must still match the view before we issue
      // even a receipt read or an explicitly requested closure.
      final unchanged = await db.transaction((txn) async {
        final sale = (await txn.query('pending')).singleOrNull;
        final openingRow = (await txn.query('opening_intent')).singleOrNull;
        return sale != null &&
            sale.length == row.length &&
            row.entries.every((e) => sale[e.key] == e.value) &&
            (record == null
                ? openingRow == null
                : openingRow?['record'] == record.encode());
      });
      if (!current || !unchanged) throw StateError('Journal changed');
      if (record == null) {
        // Authenticates site/outlet only. Never authorizes a new opening or
        // local sale disclosure; details appear only on exact receipt result.
        await widget.station.menu(widget.staff);
      } else {
        if (row['shift'] != record.intent.shiftId) {
          throw StateError('Wrong shift');
        }
        final scope = await widget.station.openingScope(widget.staff);
        if (!record.sameBinding(scope)) throw StateError('Wrong scope');
        if (!current) return false;
        pendingDetailsAuthorized = true;
      }
      if (!current) return false;
      pendingRecoveryAllowed = true;
      return true;
    } catch (_) {
      receipt = null;
      closed = false;
      confirming = false;
      message = 'Manager reconciliation required. Pending records remain held.';
      return false;
    }
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy || !ready || !current) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await operation();
    } catch (_) {
      if (!current) return;
      if (pending == null) {
        openingChecked = false;
        openingScopeVerified = false;
        shift.clear();
        opening.clear();
        quote = null;
        tender.clear();
        message = 'Could not verify this ticket or opening. Check the original record.';
      } else {
        message = 'Payment unconfirmed. Check the original receipt before collecting again.';
      }
    } finally {
      if (current) {
        setState(() => busy = false);
      }
    }
  }

  Future<bool> reserveSale(Database db, Map<String, Object?> record) =>
      db.transaction((txn) async {
        final expected = openingRecord;
        if (!current ||
            !checkoutAllowed ||
            expected == null ||
            record['shift'] != expected.intent.shiftId ||
            (await txn.query('pending', limit: 1)).isNotEmpty ||
            !await OpeningStore.saleAllowed(txn, expected)) {
          return false;
        }
        await txn.insert('pending', record);
        return true;
      });

  int get estimate => lines.fold(0, (sum, line) => sum + line.subtotal);

  Future<void> openShift() async {
    if (openingRecord != null || legacyOpeningHold || pending != null) return;
    final id = shift.text.trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id)) {
      message = 'Enter a valid shift ID.';
      return;
    }
    if (!RegExp(r'^[0-9]{1,8}$').hasMatch(opening.text)) {
      message = 'Enter whole sen from 0 to 99999999.';
      return;
    }
    final sen = int.parse(opening.text);
    final db = await database;
    final store = OpeningStore(db);
    // Check existing obligations before even asking for a new scope.
    final occupied = await db.transaction(
      (txn) async =>
          (await txn.query('pending', limit: 1)).isNotEmpty ||
          (await txn.query('pending_opening', limit: 1)).isNotEmpty ||
          (await txn.query('opening_intent', limit: 1)).isNotEmpty,
    );
    if (!current) return;
    if (occupied) {
      ready = false;
      message = 'Journal changed. Sign in again to check pending records.';
      return;
    }
    final OpeningScope scope;
    try {
      scope = await widget.station.openingScope(widget.staff);
    } catch (_) {
      message = 'Opening scope unavailable. Check access before attempting an opening.';
      return;
    }
    if (!current) return;
    final intent = OpeningIntent.create(id, sen);
    final record = OpeningRecord.pending(
      profile: widget.station.profile,
      scope: scope,
      intent: intent,
    );
    try {
      if (!await store.reserve(record)) {
        ready = false;
        message = 'Journal changed. Sign in again to check pending records.';
        return;
      }
      // A durable readback is required before the first POST. If the view
      // locks or another actor changes the journal, leave the intent held.
      if ((await store.read())?.encode() != record.encode()) {
        throw StateError('Opening record changed');
      }
    } catch (_) {
      ready = false;
      message = 'Cannot verify opening journal. Sign in again to check pending records.';
      return;
    }
    if (!current) return;
    openingRecord = record;
    openingChecked = false;
    openingScopeVerified = true;
    showOpening = false;
    try {
      final evidence = await widget.station.submitOpening(
        widget.staff,
        record.scope,
        record.intent,
      );
      if (!current) return;
      if (!evidence.enablesCheckout) {
        throw const FormatException('Unexpected opening submission decision');
      }
      openingRecord = await store.resolve(record, evidence);
      if (!current) return;
      await acceptOpening(loadMenu: true);
    } catch (_) {
      openingChecked = false;
      openingScopeVerified = false;
      message = 'Opening unconfirmed. Check access to the opening; do not retry or collect cash.';
    }
  }

  /// Recheck both current authenticated binding and exact durable disposition.
  /// Only the explicitly confirmed reconciliation action may write a fence.
  Future<bool> checkOpening({
    bool reconcile = false,
    bool loadMenu = false,
  }) async {
    final record = openingRecord;
    openingChecked = false;
    openingScopeVerified = false;
    reconciling = false;
    if (record == null ||
        legacyOpeningHold ||
        pending != null ||
        (reconcile && !record.isPending)) {
      return false;
    }
    try {
      final db = await database;
      final store = OpeningStore(db);
      final unchanged = await db.transaction(
        (txn) async =>
            (await txn.query('pending', limit: 1)).isEmpty &&
            (await txn.query('pending_opening', limit: 1)).isEmpty &&
            (await txn.query('opening_intent')).singleOrNull?['record'] ==
                record.encode(),
      );
      if (!current) return false;
      if (!unchanged) {
        ready = false;
        quote = null;
        tender.clear();
        message = 'Journal changed. Sign in again to check pending records.';
        return false;
      }
      final scope = await widget.station.openingScope(widget.staff);
      if (!current) return false;
      if (!record.sameBinding(scope)) {
        quote = null;
        tender.clear();
        message = 'Manager reconciliation required. Opening and checkout are blocked.';
        return false;
      }
      openingScopeVerified = true;
      shift.text = record.intent.shiftId;
      opening.text = '${record.intent.openingSen}';
      final evidence = reconcile
          ? await widget.station.reconcileOpening(
              widget.staff,
              record.scope,
              record.intent,
            )
          : await widget.station.lookupOpening(
              widget.staff,
              record.scope,
              record.intent,
            );
      if (!current) return false;
      openingRecord = await store.resolve(record, evidence);
      if (!current) return false;
      await acceptOpening(loadMenu: loadMenu);
      return checkoutAllowed;
    } on OpeningRefused catch (error) {
      openingChecked = false;
      quote = null;
      tender.clear();
      // A read-only unknown (409) following a matching scope remains held;
      // that scope does not prove an opening exists. Revoked/denied or other
      // refusal invalidates local disclosure and all reconciliation controls.
      if (!openingScopeVerified || error.status != 409) {
        openingScopeVerified = false;
        shift.clear();
        opening.clear();
        message = 'Manager reconciliation required. Opening and checkout are blocked.';
      } else {
        message = 'Opening remains unconfirmed. Keep the original reference and contact your manager.';
      }
      return false;
    } catch (_) {
      openingChecked = false;
      openingScopeVerified = false;
      quote = null;
      tender.clear();
      shift.clear();
      opening.clear();
      message =
          'Manager reconciliation required. Opening and checkout are blocked.';
      return false;
    }
  }

  Future<void> acceptOpening({required bool loadMenu}) async {
    final record = openingRecord!;
    if (record.enablesCheckout) {
      final db = await database;
      final unblocked = await db.transaction(
        (txn) async =>
            (await txn.query('pending', limit: 1)).isEmpty &&
            await OpeningStore.saleAllowed(txn, record),
      );
      if (!current) return;
      if (!unblocked) throw StateError('Opening journal changed');
      if (loadMenu && menu.isEmpty) {
        final refreshed = await widget.station.menu(widget.staff);
        if (!current) return;
        menu = refreshed;
        category = null;
      }
      message =
          'Practice shift ${record.intent.shiftId} open with ${money(record.intent.openingSen)}.';
    } else {
      quote = null;
      lines.clear();
      tender.clear();
      message = record.decision == OpeningEvidence.decisionFenced
          ? 'Opening fenced. The original opening cannot be submitted.'
          : 'Historical shift closed. Checkout is blocked.';
    }
    openingChecked = true;
  }

  Future<void> startAnotherOpening() async {
    final before = openingRecord;
    if (before == null || !openingChecked || before.enablesCheckout) return;
    await checkOpening();
    if (!current || !openingChecked || openingRecord!.enablesCheckout) return;
    await OpeningStore(await database).discard(openingRecord!);
    if (!current) return;
    openingRecord = null;
    openingChecked = false;
    openingScopeVerified = false;
    menu = [];
    resetOpeningForm();
  }

  void resetOpeningForm() {
    showOpening = false;
    reconciling = false;
    shift.clear();
    opening.clear();
    message = '';
  }

  Future<void> verify() async {
    if (!checkoutAllowed || !await checkOpening() || !current) return;
    final shiftId = openingRecord!.intent.shiftId;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(shiftId)) {
      message = 'Enter an open shift ID.';
      return;
    }
    final request = const Uuid().v4();
    final items = [for (final line in lines) line.request];
    final result = await widget.station.quoteDetails(
      widget.staff,
      request,
      shiftId,
      items,
      now: widget.now,
    );
    if (!current) return;
    final raw = result.lines;
    if (result.total != estimate ||
        raw is! List ||
        raw.length != lines.length ||
        lines.asMap().entries.any((e) => !e.value.matches(raw[e.key]))) {
      message = 'Prices changed. Clear the ticket and refresh availability.';
      return;
    }
    quote = request;
    total = result.total;
    expires = result.expiry;
  }

  int? get entered {
    final value = tender.text.trim();
    if (!RegExp(r'^\d{1,8}(\.\d{1,2})?$').hasMatch(value)) return null;
    final parts = value.split('.');
    final amount =
        int.parse(parts.first) * 100 +
        (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
    return amount <= 2147483647 ? amount : null;
  }

  int? get cash => (entered ?? 0) >= total ? entered : null;

  Widget amountRow(String label, int amount, {bool emphasis = false}) {
    final style = TextStyle(
      fontSize: emphasis ? 20 : 16,
      fontWeight: emphasis ? FontWeight.bold : FontWeight.normal,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Expanded(
            child: Text(money(amount), style: style, textAlign: TextAlign.end),
          ),
        ],
      ),
    );
  }

  Future<void> pay() async {
    if (!checkoutAllowed || !await checkOpening() || !current) return;
    if (!expires.isAfter(widget.now?.call() ?? DateTime.now())) {
      quote = null;
      tender.clear();
      message = 'Quote expired. Verify the ticket again.';
      return;
    }
    final profile = widget.station.profile;
    final record = {
      'slot': 1,
      'request': quote!,
      'site': profile.installation,
      'origin': profile.origin.host,
      'shift': shift.text.trim(),
      'total': total,
      'tender': cash!,
    };
    try {
      if (!await reserveSale(await database, record)) {
        ready = false;
        message = 'Journal changed. Sign in again to check pending records.';
        return;
      }
    } catch (_) {
      ready = false;
      message =
          'Could not reserve the ticket. Sign in again to check pending sales.';
      return;
    }
    if (!current) return;
    pending = record;
    await resolve(send: true);
  }

  Future<void> resolve({bool send = false, bool closeUnpaid = false}) async {
    if (!current || !await authorizePendingSale() || !current) return;
    final row = pending!;
    final amounts = (
      totalSen: row['total'] as int,
      tenderedSen: row['tender'] as int,
    );
    confirming = false;
    final requestId = row['request'] as String;
    final shiftId = row['shift'] as String;
    try {
      final received = send
          ? await widget.station.practice(
              widget.staff,
              requestId,
              shiftId,
              amounts,
            )
          : await widget.station.recoverPractice(
              widget.staff,
              requestId,
              shiftId,
              amounts,
              closeUnpaid: closeUnpaid,
            );
      if (!current) return;
      receipt = received;
      closed = receipt == null;
      // Only the authoritative exact receipt/abandonment reveals legacy data.
      pendingDetailsAuthorized = true;
    } catch (_) {
      if (!current) return;
      receipt = null;
      closed = false;
      pendingDetailsAuthorized = false;
      confirming = false;
      message = 'Payment unconfirmed. Check the original receipt before collecting again.';
    }
  }

  Future<void> next() async {
    if (!await authorizePendingSale() || !current) return;
    final count = await (await database).delete(
      'pending',
      where: 'request=?',
      whereArgs: [pending!['request']],
    );
    if (!current) return;
    if (count != 1) {
      message = 'Ticket changed. Sign in again.';
      return;
    }
    receipt = null;
    closed = false;
    pending = null;
    quote = null;
    lines.clear();
    category = null;
    tender.clear();
    ready = false;
    await load();
  }

  Widget productRow(MenuProduct product) {
    final variants = lines.where(
      (line) => line.product.item.id == product.item.id,
    );
    if (variants.isEmpty) return lineRow(product, null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in variants) lineRow(product, line),
        TextButton.icon(
          onPressed: lines.length >= 50
              ? null
              : () => setState(() => lines.add(_Line(product))),
          icon: const Icon(Icons.playlist_add),
          label: const Text('New line'),
        ),
        const Divider(),
      ],
    );
  }

  Widget lineRow(MenuProduct product, _Line? line) {
    final item = product.item;
    final quantity = line?.quantity ?? 0;
    final selected = line?.selected ?? const <String>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 17,
                    ),
                  ),
                  Text(
                    quantity == 0
                        ? money(item.price)
                        : '${money(item.price)} each',
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Remove ${item.name}',
              onPressed: line == null
                  ? null
                  : () => setState(() {
                      if (line.quantity == 1) {
                        lines.remove(line);
                      } else {
                        line.quantity--;
                      }
                    }),
              icon: const Icon(Icons.remove_circle_outline),
            ),
            Text('$quantity'),
            IconButton(
              tooltip: 'Add ${item.name}',
              onPressed: quantity >= 99 || line == null && lines.length >= 50
                  ? null
                  : () => setState(() {
                      if (line == null) {
                        lines.add(_Line(product));
                      } else {
                        line.quantity++;
                      }
                    }),
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
        ),
        if (quantity > 0)
          Wrap(
            spacing: 8,
            children: [
              for (final option in product.options)
                FilterChip(
                  label: Text('${option.name} +${money(option.price)} each'),
                  selected: selected.contains(option.id),
                  onSelected:
                      selected.length >= 10 && !selected.contains(option.id)
                      ? null
                      : (enabled) => setState(() {
                          if (enabled) {
                            selected.add(option.id);
                          } else {
                            selected.remove(option.id);
                          }
                        }),
                ),
            ],
          ),
        if (line != null)
          amountRow('Line total', line.subtotal)
        else
          const Divider(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (busy) return const LinearProgressIndicator();
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: ticketControls(context),
    );
  }

  Widget ticketControls(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (message.isNotEmpty)
          Semantics(liveRegion: true, child: Text(message)),
        if (ready && pending != null && pendingRecoveryAllowed) ...[
          if (pendingDetailsAuthorized)
            Text(
              'Shift ${pending!['shift']} · ${money(pending!['total'] as int)}',
            ),
          if (pendingDetailsAuthorized && receipt == null) ...[
            const Text('Ticket ID'),
            SelectableText(pending!['request'] as String),
          ],
          if (closed) ...[
            const Text(
              'Unpaid ticket closed. Further sales on this ticket are blocked.',
            ),
            FilledButton(
              onPressed: () => run(next),
              child: const Text('Next ticket'),
            ),
          ] else if (receipt == null) ...[
            const Text('Pending practice sale. Do not collect again.'),
            FilledButton(
              onPressed: () => run(() => resolve()),
              child: const Text('Check receipt'),
            ),
            if (confirming) ...[
              const Text(
                'An unpaid ticket will close permanently. A paid ticket will return its receipt.',
              ),
              OutlinedButton(
                onPressed: () => run(() => resolve(closeUnpaid: true)),
                child: const Text('Confirm closure'),
              ),
              TextButton(
                onPressed: () => setState(() => confirming = false),
                child: const Text('Cancel'),
              ),
            ] else
              TextButton(
                onPressed: () => setState(() => confirming = true),
                child: const Text('Close if unpaid'),
              ),
          ] else ...[
            amountRow('Cash received', pending!['tender'] as int),
            Text(
              'Paid · Change ${money(receipt!.changeSen)}',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 16),
            const Text('Receipt ID'),
            SelectableText(receipt!.receiptId),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => run(next),
              child: const Text('Next ticket'),
            ),
          ],
        ] else if (pending != null) ...[
          const Text(
            'Manager reconciliation required. Pending records remain held.',
          ),
        ] else if (ready && !checkoutAllowed) ...[
          if (legacyOpeningHold)
            const Text(
              'Manager reconciliation required. Opening and checkout are blocked.',
            )
          else if (openingRecord != null) ...[
            if (openingScopeVerified) ...[
              Text(
                'Shift ${openingRecord!.intent.shiftId} · ${money(openingRecord!.intent.openingSen)}',
              ),
              const Text('Original opening reference'),
              SelectableText(openingRecord!.intent.intentId),
            ],
            FilledButton(
              onPressed: () => run(() async {
                await checkOpening(loadMenu: true);
              }),
              child: const Text('Check opening'),
            ),
            if (openingScopeVerified && openingRecord!.isPending)
              if (reconciling) ...[
                const Text(
                  'If no opening exists, this permanently fences the original intent. If it exists, its recorded disposition is returned.',
                ),
                OutlinedButton(
                  onPressed: () => run(() async {
                    await checkOpening(reconcile: true, loadMenu: true);
                  }),
                  child: const Text('Confirm opening reconciliation'),
                ),
                TextButton(
                  onPressed: () => setState(() => reconciling = false),
                  child: const Text('Cancel'),
                ),
              ] else
                TextButton(
                  onPressed: () => setState(() => reconciling = true),
                  child: const Text('Reconcile opening'),
                ),
            if (openingScopeVerified &&
                openingChecked &&
                !openingRecord!.enablesCheckout)
              TextButton(
                onPressed: () => run(startAnotherOpening),
                child: const Text('Start another practice shift'),
              ),
          ] else if (showOpening) ...[
            TextField(
              controller: shift,
              decoration: const InputDecoration(labelText: 'Practice shift ID'),
            ),
            TextField(
              controller: opening,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Opening float (sen)',
              ),
            ),
            FilledButton(
              onPressed: () => run(openShift),
              child: const Text('Confirm opening'),
            ),
            TextButton(
              onPressed: () => setState(resetOpeningForm),
              child: const Text('Cancel opening'),
            ),
          ] else
            TextButton(
              onPressed: () => setState(() {
                showOpening = true;
                message = '';
              }),
              child: const Text('Open practice shift'),
            ),
        ] else if (ready && checkoutAllowed && quote == null) ...[
          Text('Shift ${openingRecord!.intent.shiftId}'),
          const SizedBox(height: 16),
          if (lines.isNotEmpty)
            TextButton(
              onPressed: () => setState(() {
                lines.clear();
                message =
                    'Ticket cleared. Refresh availability before continuing.';
              }),
              child: const Text('Clear ticket'),
            ),
          if (lines.isEmpty)
            TextButton.icon(
              onPressed: () => run(() async {
                if (!await checkOpening() || !current) return;
                menu = await widget.station.menu(widget.staff);
                category = null;
              }),
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh availability'),
            ),
          if (menu.isEmpty) const Text('No items available'),
          Wrap(
            spacing: 8,
            children: [
              for (final value in <String?>{
                null,
                for (final product in menu) product.category,
              })
                ChoiceChip(
                  label: Text(value ?? 'All items'),
                  selected: category == value,
                  onSelected: (_) => setState(() => category = value),
                ),
            ],
          ),
          for (final product in menu)
            if (category == null || category == product.category)
              productRow(product),
          if (lines.isNotEmpty)
            Text('${lines.length} / 50 ticket lines · all categories'),
          if (estimate > 2147483647)
            const Text('Ticket exceeds the payment limit.'),
          FilledButton(
            onPressed: lines.isEmpty || estimate > 2147483647
                ? null
                : () => run(verify),
            child: Text('Verify shift and total · ${money(estimate)}'),
          ),
        ] else if (ready && checkoutAllowed) ...[
          Text('Shift ${openingRecord!.intent.shiftId}'),
          Card(
            color: Colors.white,
            elevation: 0,
            margin: const EdgeInsets.symmetric(vertical: 16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in lines) ...[
                    amountRow(
                      '${line.quantity} × ${line.product.item.name}',
                      line.subtotal,
                    ),
                    for (final option in line.options)
                      Text('+ ${option.name} · ${money(option.price)} each'),
                  ],
                  const Divider(),
                  amountRow('Total', total, emphasis: true),
                ],
              ),
            ),
          ),
          TextField(
            controller: tender,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Play cash received (RM)',
              errorText: tender.text.isEmpty || entered != null
                  ? null
                  : 'Enter a valid amount, e.g. 20.00',
            ),
            onChanged: (_) => setState(() {}),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final amount in {total, 1000, 2000, 5000, 10000})
                if (amount >= total)
                  ActionChip(
                    label: Text(amount == total ? 'Exact' : money(amount)),
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      setState(() => tender.text = decimal(amount));
                    },
                  ),
            ],
          ),
          if (entered != null)
            Semantics(
              liveRegion: true,
              child: amountRow(
                cash == null ? 'Still due' : 'Change',
                (entered! - total).abs(),
                emphasis: true,
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: cash == null ? null : () => run(pay),
            child: const Text('Confirm practice sale'),
          ),
          TextButton(
            onPressed: () => setState(() {
              quote = null;
              tender.clear();
            }),
            child: const Text('Edit ticket'),
          ),
        ],
      ],
    );
  }
}
