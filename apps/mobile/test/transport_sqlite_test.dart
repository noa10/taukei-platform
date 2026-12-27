import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/journal.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, sampleReceipt;

void main() {
  if (Installation.a.origin != Installation.a.secureOrigin) return;
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final rows = File('test/upgrade-1bd4b7f.jsonl').readAsLinesSync();
  for (final (index, raw) in rows.indexed) {
    test('SQLite transport migration and restart fixture $index', () async {
      final dir = await Directory.systemTemp.createTemp('taukei-journal-');
      addTearDown(() => dir.delete(recursive: true));
      await databaseFactory.setDatabasesPath(dir.path);
      final journal = SqliteJournal(upgradeSite: Installation.a);
      addTearDown(journal.close);
      expect(await journal.read(), isNull);
      final other = await databaseFactory.openDatabase(
        '${dir.path}/${journal.filename}',
        options: OpenDatabaseOptions(singleInstance: false),
      );
      addTearDown(other.close);
      Future<String?> stored() async =>
          (await other.query('register')).single['record'] as String?;
      await other.update('register', {'record': raw});
      final preview = (await journal.read())!;
      for (final value in ['null', 'false', '1', '"true"']) {
        final bad = preview.encode().replaceFirst(
          '"lookupOnly":true',
          '"lookupOnly":$value',
        );
        expect(() => RecordSlot.decode(bad), throwsFormatException);
      }
      expect(await stored(), raw);
      final api = FakeApi(Installation.a)..signInResult = Failure.access;
      final till = Register(api, journal);
      addTearDown(till.dispose);
      await till.open();
      await till.signIn('invalid');
      expect(await stored(), raw);
      expect(api.lookups, isEmpty);
      await other.update('register', {
        'record': rows[(index + 1) % rows.length],
      });
      final newer = await journal.read();
      expect(newer!.encode(), isNot(preview.encode()));
      await expectLater(journal.bindAfterSignIn(preview), throwsStateError);
      expect(await stored(), rows[(index + 1) % rows.length]);
      await other.update('register', {'record': raw});
      await other.execute(
        "CREATE TRIGGER fail_write BEFORE UPDATE ON register BEGIN SELECT RAISE(ABORT,'fault'); END",
      );
      await expectLater(
        journal.bindAfterSignIn(preview),
        throwsA(isA<DatabaseException>()),
      );
      expect(await stored(), raw);
      await other.execute('DROP TRIGGER fail_write');
      api.signInResult = true;
      api.lookupResults.add(Failure.missing);
      await till.signIn('valid');
      expect(api.lookups, hasLength(1));
      expect(await stored(), preview.encode());
      expect(till.canResend, isFalse);
      await journal.close();
      final reopened = SqliteJournal();
      addTearDown(reopened.close);
      final resumed = Register(api, reopened);
      addTearDown(resumed.dispose);
      api.lookupResults.add(sampleReceipt());
      await resumed.open();
      await resumed.signIn('valid');
      await resumed.resend();
      expect(resumed.view, TillView.checking);
      expect(api.lookups, hasLength(2));
      expect(api.posts, isEmpty);
      expect(await stored(), preview.encode());
    });
  }
}
