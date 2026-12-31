import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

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

Future<Database> openPracticeJournal() => openDatabase(
  'taukei-practice.db',
  version: 3,
  onCreate: (db, version) async {
    await db.execute(
      'CREATE TABLE pending(slot INTEGER PRIMARY KEY CHECK(slot=1), request TEXT NOT NULL, origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, total INTEGER NOT NULL, tender INTEGER NOT NULL)',
    );
    await db.execute(_openingTable);
  },
  onUpgrade: (db, oldVersion, newVersion) async {
    if (oldVersion < 2) {
      await db.execute(_openingTable);
    } else if (oldVersion < 3) {
      await db.execute(
        "ALTER TABLE pending_opening ADD COLUMN attempt TEXT NOT NULL DEFAULT ''",
      );
    }
  },
);

const _openingTable =
    'CREATE TABLE pending_opening(slot INTEGER PRIMARY KEY CHECK(slot=1), origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, opening INTEGER NOT NULL, attempt TEXT NOT NULL)';

class PracticeCounter extends StatefulWidget {
  const PracticeCounter(
    this.station,
    this.staff,
    this.menu, {
    super.key,
    this.journal,
    this.now,
  });
  final DateTime Function()? now;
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
  bool retryOpening = false;
  String? openingAttempt;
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
    try {
      final db = await database;
      final records = await db.transaction((txn) async => (
        await txn.query('pending'),
        await txn.query('pending_opening'),
      ));
      final rows = records.$1;
      final openings = records.$2;
      if (!mounted) return;
      pending = rows.firstOrNull;
      if (openings.isEmpty) resetOpening();
      final profile = widget.station.profile;
      if (openings.isNotEmpty) {
        final saved = openings.single;
        final id = saved['shift'];
        final sen = saved['opening'];
        final attempt = saved['attempt'];
        if (attempt is! String ||
            saved['site'] != profile.installation ||
            saved['origin'] != profile.origin.host ||
            id is! String ||
            !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id) ||
            sen is! int ||
            sen < 0 ||
            sen > 99999999) {
          message = 'Pending opening belongs to another station or is invalid. Contact your manager.';
          return;
        }
        shift.text = id;
        opening.text = '$sen';
        showOpening = true;
        retryOpening = true;
        openingAttempt = attempt;
        message = pending == null
            ? 'Opening unconfirmed. Retry with the same shift ID and float.'
            : 'Recover the pending ticket first, then retry the unconfirmed opening.';
      }
      if (pending != null &&
          (pending!['site'] != profile.installation ||
              pending!['origin'] != profile.origin.host)) {
        message =
            'Pending ticket belongs to another station. Contact your manager.';
        return;
      }
      ready = true;
    } on Exception {
      message = 'Cannot check pending sales. Contact your manager.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy || !ready) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await operation();
    } on Exception {
      if (!mounted) return;
      message = pending == null
          ? 'Could not verify this ticket. Check the shift and connection.'
          : 'Payment unconfirmed. Check the original receipt before collecting again.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<bool> reserve(Database db, String table, Map<String, Object?> record) =>
      db.transaction((txn) async {
        if ((await txn.query('pending', limit: 1)).isNotEmpty ||
            (await txn.query('pending_opening', limit: 1)).isNotEmpty) {
          return false;
        }
        await txn.insert(table, record);
        return true;
      });

  int get estimate => lines.fold(0, (sum, line) => sum + line.subtotal);

  Future<void> openShift() async {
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
    final wasRetry = retryOpening;
    final attempt = const Uuid().v4();
    if (!wasRetry) {
      try {
        final reserved = await reserve(db, 'pending_opening', {
          'slot': 1,
          'origin': widget.station.profile.origin.host,
          'site': widget.station.profile.installation,
          'shift': id,
          'opening': sen,
          'attempt': attempt,
        });
        if (!reserved) {
          ready = false;
          message = 'Journal changed. Sign in again to check pending records.';
          return;
        }
      } on Exception {
        ready = false;
        message = 'Cannot reserve opening. Sign in again to check pending records.';
        return;
      }
      retryOpening = true;
    } else {
      final claimed = await db.transaction((txn) async {
        if ((await txn.query('pending', limit: 1)).isNotEmpty) return 0;
        return txn.update(
          'pending_opening',
          {'attempt': attempt},
          where: 'slot=? AND attempt=? AND origin=? AND site=? AND shift=? AND opening=?',
          whereArgs: [
            1,
            openingAttempt,
            widget.station.profile.origin.host,
            widget.station.profile.installation,
            id,
            sen,
          ],
        );
      });
      if (claimed != 1) {
        ready = false;
        message =
            'Opening changed. Sign in again to check the pending opening.';
        return;
      }
    }
    openingAttempt = attempt;
    try {
      await widget.station.openPractice(widget.staff, id, sen);
    } on OpeningRefused catch (error) {
      if (wasRetry) {
        message = 'Opening remains unconfirmed. Contact a manager before changing the shift ID or float.';
      } else {
        final deleted = await db.delete(
          'pending_opening',
          where: 'slot=? AND attempt=?',
          whereArgs: [1, attempt],
        );
        if (deleted == 1) {
          retryOpening = false;
          openingAttempt = null;
          message = error.status == 403
              ? 'Opening refused. Check your permissions.'
              : 'Opening refused. Check the shift ID and existing shift.';
        } else {
          ready = false;
          message =
              'Opening changed. Sign in again to check the pending opening.';
        }
      }
      return;
    } on Exception {
      message = 'Opening unconfirmed. Retry with the same shift ID and float.';
      return;
    }
    final deleted = await db.delete(
      'pending_opening',
      where: 'slot=? AND attempt=?',
      whereArgs: [1, attempt],
    );
    if (!mounted) return;
    if (deleted != 1) {
      ready = false;
      message = 'Opening changed. Sign in again to check the pending opening.';
      return;
    }
    resetOpening();
    message = 'Practice shift $id open with ${money(sen)}.';
  }

  void resetOpening() {
    retryOpening = false;
    showOpening = false;
    opening.clear();
    message = '';
  }

  Future<void> verify() async {
    final shiftId = shift.text.trim();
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
    if (!mounted) return;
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
      if (!await reserve(await database, 'pending', record)) {
        ready = false;
        message = 'Journal changed. Sign in again to check pending records.';
        return;
      }
    } on Exception {
      ready = false;
      message =
          'Could not reserve the ticket. Sign in again to check pending sales.';
      return;
    }
    if (!mounted) return;
    pending = record;
    await resolve(send: true);
  }

  Future<void> resolve({bool send = false, bool closeUnpaid = false}) async {
    final row = pending!;
    final amounts = (
      totalSen: row['total'] as int,
      tenderedSen: row['tender'] as int,
    );
    confirming = false;
    final requestId = row['request'] as String;
    final shiftId = row['shift'] as String;
    receipt = send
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
    closed = receipt == null;
  }

  Future<void> next() async {
    final count = await (await database).delete(
      'pending',
      where: 'request=?',
      whereArgs: [pending!['request']],
    );
    if (!mounted) return;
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
        if (ready && pending != null) ...[
          Text(
            'Shift ${pending!['shift']} · ${money(pending!['total'] as int)}',
          ),
          if (receipt == null) ...[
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
        ] else if (ready && quote == null) ...[
          TextField(
            controller: shift,
            readOnly: retryOpening,
            decoration: InputDecoration(
              labelText: showOpening ? 'Practice shift ID' : 'Open shift ID',
            ),
          ),
          if (showOpening) ...[
            TextField(
              controller: opening,
              readOnly: retryOpening,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Opening float (sen)',
              ),
            ),
            FilledButton(
              onPressed: () => run(openShift),
              child: Text(retryOpening ? 'Retry opening' : 'Confirm opening'),
            ),
            TextButton(
              onPressed: retryOpening ? null : () => setState(resetOpening),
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
          if (!retryOpening) ...[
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
          ],
        ] else if (ready) ...[
          Text('Shift ${shift.text.trim()}'),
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
