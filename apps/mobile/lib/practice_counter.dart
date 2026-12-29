import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'station.dart';

const practiceEnabled =
    String.fromEnvironment('TAUKEI_CASH_LAB') == 'synthetic';

String money(int sen) => 'RM ${(sen / 100).toStringAsFixed(2)}';

Future<Database> openPracticeJournal() => openDatabase(
  'taukei-practice.db',
  version: 1,
  onCreate: (db, version) => db.execute(
    'CREATE TABLE pending(slot INTEGER PRIMARY KEY CHECK(slot=1), request TEXT NOT NULL, origin TEXT NOT NULL, site TEXT NOT NULL, shift TEXT NOT NULL, total INTEGER NOT NULL, tender INTEGER NOT NULL)',
  ),
);

class PracticeCounter extends StatefulWidget {
  const PracticeCounter(
    this.station,
    this.staff,
    this.menu, {
    super.key,
    this.journal,
  });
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
  final tender = TextEditingController();
  final quantities = <String, int>{};
  final extras = <String, Set<String>>{};
  String message = '';
  String? quote;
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
    tender.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final rows = await (await database).query('pending');
      if (!mounted) return;
      pending = rows.firstOrNull;
      final profile = widget.station.profile;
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

  int subtotal(MenuProduct product) {
    final selected = extras[product.item.id];
    final unit = product.options
        .where((option) => selected?.contains(option.id) == true)
        .fold(product.item.price, (sum, option) => sum + option.price);
    return unit * (quantities[product.item.id] ?? 0);
  }

  int get estimate =>
      widget.menu.fold(0, (sum, product) => sum + subtotal(product));

  Future<void> verify() async {
    final shiftId = shift.text.trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(shiftId)) {
      message = 'Enter an open shift ID.';
      return;
    }
    final request = const Uuid().v4();
    final items = [
      for (final entry in quantities.entries)
        {
          'productId': entry.key,
          'quantity': entry.value,
          'modifiers': extras[entry.key]?.toList() ?? <String>[],
        },
    ];
    final amount = await widget.station.quote(
      widget.staff,
      request,
      shiftId,
      items,
    );
    if (!mounted) return;
    if (amount != estimate) {
      message = 'Prices changed. Sign in again to refresh the menu.';
      return;
    }
    quote = request;
    total = amount;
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
      await (await database).insert('pending', record);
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
    quantities.clear();
    extras.clear();
    tender.clear();
  }

  Widget productRow(MenuProduct product) {
    final item = product.item;
    final quantity = quantities[item.id] ?? 0;
    final selected = extras.putIfAbsent(item.id, () => {});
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
              onPressed: quantity == 0
                  ? null
                  : () => setState(() {
                      if (quantity == 1) {
                        quantities.remove(item.id);
                        selected.clear();
                      } else {
                        quantities[item.id] = quantity - 1;
                      }
                    }),
              icon: const Icon(Icons.remove_circle_outline),
            ),
            Text('$quantity'),
            IconButton(
              tooltip: 'Add ${item.name}',
              onPressed:
                  quantity >= 99 || quantity == 0 && quantities.length >= 50
                  ? null
                  : () => setState(() => quantities[item.id] = quantity + 1),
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
        if (quantity > 0) amountRow('Line total', subtotal(product)),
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
            decoration: const InputDecoration(labelText: 'Open shift ID'),
          ),
          const SizedBox(height: 16),
          if (widget.menu.isEmpty) const Text('No items available'),
          for (final product in widget.menu) productRow(product),
          FilledButton(
            onPressed: quantities.isEmpty ? null : () => run(verify),
            child: Text('Verify shift and total · ${money(estimate)}'),
          ),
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
                  for (final product in widget.menu)
                    if (quantities.containsKey(product.item.id)) ...[
                      amountRow(
                        '${quantities[product.item.id]} × ${product.item.name}',
                        subtotal(product),
                      ),
                      for (final option in product.options)
                        if (extras[product.item.id]?.contains(option.id) ==
                            true)
                          Text(
                            '+ ${option.name} · ${money(option.price)} each',
                          ),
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
                      setState(
                        () => tender.text = (amount / 100).toStringAsFixed(2),
                      );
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
