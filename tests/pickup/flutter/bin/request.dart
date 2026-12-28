import 'dart:convert';
import 'dart:io';

import 'package:pickup_lab/guest.dart';

Future<void> main(List<String> args) async {
  final guest = Guest(Uri.parse(args.first), File(args[1]));
  print(
    jsonEncode(
      await guest.run(args.length > 2 ? args[2] : null, args.length > 3),
    ),
  );
}
