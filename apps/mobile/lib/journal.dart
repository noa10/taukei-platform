import 'dart:io';

import 'package:sqflite/sqflite.dart';

import 'checkout.dart';

/// Only allow a supervised, same-installation upgrade. Decode the complete
/// candidate canonically before changing a single byte in durable storage.
RecordSlot decodeForUpgrade(String raw, Installation site) {
  if (site.origin != site.secureOrigin) throw const FormatException();
  final old = '"origin":"http://127.0.0.1:${site.port}"';
  final current = '"origin":"${site.secureOrigin}"';
  final candidate = RecordSlot.decode(raw.replaceFirst(old, current));
  if (candidate.attempt.site != site ||
      candidate.encode().replaceFirst(current, old) != raw) {
    throw const FormatException('Unexpected checkout origin');
  }
  if (candidate.lookupOnly) throw const FormatException();
  return RecordSlot(
    candidate.attempt,
    lookupOnly: true,
    marker: candidate.marker,
    cashRecorded: candidate.cashRecorded,
    changeRecorded: candidate.changeRecorded,
    reconcile: candidate.reconcile,
    receipt: candidate.receipt,
  );
}

/// Compare-and-swap protects the single slot even if two UI instances see
/// the same old state. Never fall back to memory when the database is busy.
class SqliteJournal implements UpgradeJournal {
  SqliteJournal({this.upgradeSite, this.filename = 'tauke-checkout.db'});
  final String filename;
  final Installation? upgradeSite;
  // Each preview owns its exact CAS input, even across overlapping reads.
  final _observed = Expando<String>();
  Database? _db;
  RandomAccessFile? _lease;
  // POSIX locks protect against other processes. A single UI isolate
  // must also prevent a second local handle from releasing the lock.
  static final _owners = <String>{};

  Future<Database> _open() async {
    if (_db case final open?) return open;
    final path = '${await getDatabasesPath()}/$filename';
    if (_lease == null) {
      if (!_owners.add(path)) throw StateError('Register already in use');
      RandomAccessFile? file;
      try {
        await Directory(path).parent.create(recursive: true);
        file = await File('$path.lock').open(mode: FileMode.append);
        await file.lock(FileLock.exclusive);
        _lease = file;
      } catch (_) {
        await file?.close();
        _owners.remove(path);
        rethrow;
      }
    }
    final initialized = File('$path.initialized');
    if (await initialized.exists() && !await File(path).exists()) {
      throw StateError('Checkout database is missing');
    }
    final db = await openDatabase(
      path,
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA synchronous=FULL');
      },
      onCreate: (db, _) async {
        if (await initialized.exists()) {
          throw StateError('Cannot recreate checkout database');
        }
        await db.execute(
          'CREATE TABLE register (id INTEGER PRIMARY KEY CHECK (id = 1), record TEXT)',
        );
        await db.insert('register', {'id': 1});
      },
    );
    if (!await initialized.exists()) {
      await initialized.writeAsString('1', flush: true);
    }
    return _db = db;
  }

  @override
  Future<RecordSlot?> read() async {
    final rows = await (await _open()).query('register');
    final raw = rows.single['record'] as String?;
    if (raw == null) return null;
    try {
      final saved = RecordSlot.decode(raw);
      if (saved.lookupOnly) _observed[saved] = raw;
      return saved;
    } on FormatException {
      final site = upgradeSite;
      if (site == null) rethrow;
      final upgraded = decodeForUpgrade(raw, site);
      _observed[upgraded] = raw;
      return upgraded;
    }
  }

  @override
  Future<RecordSlot> bindAfterSignIn(RecordSlot preview) async {
    final raw = _observed[preview];
    if (raw == null) throw StateError('Unrecognized upgrade preview');
    if (raw == preview.encode()) {
      final rows = await (await _open()).query('register');
      if (rows.single['record'] != raw) {
        throw StateError('Held checkout changed during sign-in');
      }
      return preview;
    }
    if (decodeForUpgrade(raw, upgradeSite!).encode() != preview.encode()) {
      throw StateError('Checkout changed during sign-in');
    }
    await _replaceRaw(raw, preview);
    _observed[preview] = null;
    return preview;
  }

  @override
  Future<void> replace(RecordSlot? previous, RecordSlot? next) =>
      _replaceRaw(previous?.encode(), next);

  Future<void> _replaceRaw(String? previous, RecordSlot? next) async {
    final db = await _open();
    await db.transaction((tx) async {
      final count = await tx.rawUpdate(
        'UPDATE register SET record = ? WHERE id = 1 AND record IS ?',
        [next?.encode(), previous],
      );
      if (count != 1) throw StateError('Checkout changed in another instance');
    });
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
    final lease = _lease;
    if (lease != null) {
      await lease.close();
      _lease = null;
      _owners.remove('${await getDatabasesPath()}/$filename');
    }
  }
}
