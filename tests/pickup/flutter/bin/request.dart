import 'dart:convert';
import 'dart:io';

import 'package:pickup_lab/guest.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2 ||
      args.length > 4 ||
      (args.length == 4 && args.last != 'drop')) {
    throw ArgumentError('Expected origin journal [action [drop]]');
  }
  final guest = Guest(Uri.parse(args.first), File(args[1]));
  print(
    jsonEncode(
      await guest.run(args.length > 2 ? args[2] : null, args.length > 3),
    ),
  );
}
