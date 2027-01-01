// Opt-in disposable macOS host-process probe. No Android/device claim.
// The writer intentionally kills only its own Flutter test process after
// SQLite commits; a second invocation opens the same synthetic database.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/opening.dart';
import 'package:tauke_merchant/practice_counter.dart';
import 'package:tauke_merchant/release_profile.dart';

void main() {
  const mode = String.fromEnvironment('TAUKEI_OPENING_PROCESS_PROBE');
  test('host process death preserves exact pending opening', () async {
    expect(Platform.isMacOS, true);
    expect(['writer', 'reader'], contains(mode));
    final path = Platform.environment['TAUKEI_OPENING_PROCESS_DIR'];
    expect(path, isNotNull);
    final dir = Directory(path!).resolveSymbolicLinksSync();
    // Explicit fixture marker and dedicated temp directory, never an app DB.
    expect(dir, startsWith('/private/tmp/taukei-m1-03-evidence.'));
    expect(dir, endsWith('/process-db'));
    expect(
      File('$dir/fixture-only').readAsStringSync(),
      'synthetic-host-probe',
    );
    final profile = ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!;
    final scope = OpeningScope.parse({
      'schemaVersion': 1,
      'installationId': 'central',
      'outletId': 'outlet-central',
      'staffId': 'clerk',
      'sessionVersion': 1,
      'deviceFingerprint': List.filled(32, 'AA').join(':'),
      'openingEvidenceEligible': true,
    }, profile);
    const intent = OpeningIntent(
      intentId: '10000000-0000-4000-8000-000000000003',
      shiftId: 'host-crash',
      openingSen: 20000,
    );
    final expected = OpeningRecord.pending(
      profile: profile,
      scope: scope,
      intent: intent,
    );
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await databaseFactory.setDatabasesPath(dir);
    if (mode == 'writer') {
      expect(File('$dir/taukei-practice.db').existsSync(), false);
      final db = await openPracticeJournal();
      expect(await OpeningStore(db).reserve(expected), true);
      expect((await OpeningStore(db).read())!.encode(), expected.encode());
      File('$dir/committed-before-kill')
          .writeAsStringSync(expected.encode(), flush: true);
      // Intentionally do not close the database or run normal teardown.
      Process.killPid(pid, ProcessSignal.sigkill);
      fail('writer did not terminate');
    }
    final db = await openPracticeJournal();
    addTearDown(db.close);
    final retained = (await OpeningStore(db).read())!;
    expect(retained.encode(), expected.encode());
    expect(
      retained.encode(),
      File('$dir/committed-before-kill').readAsStringSync(),
    );
    expect(retained.isPending, true);
    expect(await OpeningStore.saleAllowed(db, retained), false);
    expect(await OpeningStore(db).reserve(expected), false);
    expect(await db.query('pending'), isEmpty);
  }, skip: mode.isEmpty);
}
