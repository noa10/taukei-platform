import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tauke_merchant/practice_counter.dart';
import 'package:tauke_merchant/release_profile.dart';
import 'package:tauke_merchant/station_access.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  testWidgets('device approval, lost reply, scoped menu and background lock', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var ready = false;
    var wrong = true;
    var catalogRequests = 0;
    var scopeRequests = 0;
    const setup = MethodChannel('taukei/setup');
    const station = MethodChannel('taukei/station');
    messenger.setMockMethodCallHandler(setup, (call) async {
      switch (call.method) {
        case 'ready':
          return ready;
        case 'key':
          return Uint8List.fromList([1]);
        case 'install':
          ready = true;
          return true;
        default:
          fail(call.method);
      }
    });
    messenger.setMockMethodCallHandler(station, (call) async {
      if (call.arguments['op'] == 'enroll') {
        throw PlatformException(code: 'LOCKED');
      }
      if (call.arguments['op'] == 'opening-scope') {
        scopeRequests++;
        if (call.arguments['bearer'] == 'invalid') {
          throw PlatformException(code: 'REFUSED', details: 401);
        }
        return jsonEncode({
          'schemaVersion': 1,
          'installationId': 'central',
          'outletId': 'outlet-central',
          'staffId': 'clerk',
          'sessionVersion': 1,
          'deviceFingerprint': List.filled(32, 'AA').join(':'),
          'openingEvidenceEligible': true,
        });
      }
      expect(call.arguments['op'], 'catalog');
      catalogRequests++;
      return '{"installationId":"central","outletId":"outlet-${wrong ? 'other' : 'central'}","products":[{"name":"Rice","priceSen":500,"id":"rice","modifiers":[]}]}';
    });
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final journal = (await tester.runAsync(() async {
      await databaseFactory.setDatabasesPath(dir.path);
      return openPracticeJournal();
    }))!;
    addTearDown(() => journal.close());
    await tester.pumpWidget(
      StationAccess(
        ReleaseProfile.parse('central', 'pos.example.org', 'mtls')!,
        ca: 'AQ==',
        practiceJournal: journal,
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.scrollUntilVisible(
        target,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('Get device key');
    await tester.enterText(find.byType(TextField), 'AQ==');
    await tap('Verify certificate');
    await tester.enterText(find.byType(TextField).first, 'owner');
    await tester.enterText(find.byType(TextField).last, 'a' * 64);
    await tap('Enroll device');
    expect(find.textContaining('Enrollment unconfirmed'), findsOneWidget);
    await tap('Already enrolled? Sign in');
    if (practiceEnabled) {
      await tester.enterText(find.byType(TextField), 'invalid');
      await tap('View menu');
      expect(find.text('Staff sign-in'), findsOneWidget);
      expect(find.text('Open practice shift'), findsNothing);
      expect(catalogRequests, 0);
      await tester.enterText(find.byType(TextField), 'cashier');
      await tap('View menu');
      expect(find.text('Open practice shift'), findsOneWidget);
      expect(find.text('Rice'), findsNothing);
      expect(catalogRequests, 0);
      expect(scopeRequests, 2);
    } else {
      for (final mismatch in [true, false]) {
        wrong = mismatch;
        await tester.enterText(find.byType(TextField), 'cashier');
        await tap('View menu');
        expect(find.text('Rice'), wrong ? findsNothing : findsOneWidget);
      }
      expect(find.text('RM 5.00'), findsOneWidget);
      expect(catalogRequests, 2);
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Rice'), findsNothing);
    expect(find.text('Staff sign-in'), findsOneWidget);
  });
}
