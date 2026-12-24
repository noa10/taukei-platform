// Host driver for a synthetic device test. Supply the short-lived cashier
// token via stdin. No token or test switches are built into the app.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      ![
        'submit',
        'recover',
        'receipt',
        'change',
        'reboot',
      ].contains(args.last)) {
    throw ArgumentError(
      'Pass the local VM service URL and submit, recover, receipt, change or reboot.',
    );
  }
  final url = Uri.parse(args.first);
  if (url.host != '127.0.0.1' && url.host != 'localhost') {
    throw ArgumentError('Use a loopback VM service only');
  }
  final token = (await stdin.transform(utf8.decoder).join()).trim();
  if (token.isEmpty) throw StateError('Missing cashier token');
  final driver = await FlutterDriver.connect(
    dartVmServiceUrl: args.first,
    printCommunication: false,
    logCommunicationToFile: false,
  );
  try {
    const timeout = Duration(seconds: 20);
    Future<void> tap(SerializableFinder target) async {
      await driver.scrollIntoView(target, timeout: timeout);
      await driver.tap(target, timeout: timeout);
    }

    await driver.waitFor(
      find.text(args.last == 'submit' ? 'Staff sign-in' : 'Resume checkout'),
      timeout: timeout,
    );
    await tap(find.byValueKey('staff-token'));
    await driver.enterText(token, timeout: timeout);
    await tap(find.text('Sign in'));
    if (args.last == 'submit') {
      await tap(find.text('Use this shift'));
      await tap(find.text('Prepare checkout'));
      await tap(find.text('Confirm cash received'));
      await driver.runUnsynchronized(() async {
        await driver.waitFor(find.text('Checking payment'), timeout: timeout);
      });
      stdout.writeln(
        'Submission started. Confirm server commit before terminating the app.',
      );
    } else {
      await driver.waitFor(find.text('Receipt ID'), timeout: timeout);
      await driver.waitFor(find.text('RM5.00'), timeout: timeout);
      await driver.waitFor(find.text('RM15.00'), timeout: timeout);
      await driver.waitFor(find.text('RM20.00'), timeout: timeout);
      if (args.last == 'change') {
        await tap(find.text('I already gave change'));
      }
      if (args.last == 'change' || args.last == 'reboot') {
        await driver.waitFor(
          find.text('Change recorded. Do not give change again.'),
          timeout: timeout,
        );
      }
      final receipt = await driver.getText(
        find.byValueKey('receipt-id'),
        timeout: timeout,
      );
      if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(receipt)) {
        throw StateError('Missing receipt');
      }
      stdout.writeln(
        'Recovered RM15.00, RM20.00 tendered, RM5.00 change. Receipt $receipt',
      );
    }
  } finally {
    await driver.close();
  }
}
