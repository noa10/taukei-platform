// This is a test-only entrypoint. Never enable the driver in the shipped app.
import 'package:flutter_driver/driver_extension.dart';
import 'package:tauke_merchant/main.dart' as merchant;

void main() {
  enableFlutterDriverExtension();
  merchant.main();
}
