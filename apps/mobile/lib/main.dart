import 'dart:io';

import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import 'device.dart';
import 'release_profile.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'checkout.dart';
import 'journal.dart';
import 'register.dart';
import 'register_api.dart';

const pandan = Color(0xff005a35);
const ink = Color(0xff092718);
const cream = Color(0xfffaf7ed);
const paper = Color(0xfffffefa);
const mint = Color(0xff72f3ae);
const sage = Color(0xffe6efe5);
const line = Color(0xffd8dfd2);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    for (final name in ['DM-Sans', 'Fraunces']) {
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString('assets/$name.txt'));
    }
  });
  const target = String.fromEnvironment(
    'TAUKEI_INSTALLATION',
    defaultValue: 'a',
  );
  const mode = String.fromEnvironment('TAUKEI_TRANSPORT', defaultValue: 'http');
  const host = String.fromEnvironment('TAUKEI_STAFF_HOST');
  if (!kDebugMode || host.isNotEmpty) {
    final profile = kReleaseMode && Platform.isAndroid
        ? ReleaseProfile.parse(target, host, mode)
        : null;
    runApp(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Text(
                profile == null
                    ? 'Till locked. Invalid installation profile.'
                    : 'Till locked. Device enrollment required for ${profile.installation} at ${profile.origin.host}.',
              ),
            ),
          ),
        ),
      ),
    );
    return;
  }
  if ((mode != "http" && mode != "mtls") || (target != 'a' && target != 'b')) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Text('This build has no approved test installation.'),
            ),
          ),
        ),
      ),
    );
    return;
  }
  final site = Installation.values.byName(target);
  var api = MerchantApi(site);
  if (mode == 'mtls') {
    try {
      final dir = Directory('${await getDatabasesPath()}/device-${site.name}');
      final key = Platform.isAndroid
          ? await const MethodChannel("taukei/device")
                .invokeMethod<Uint8List>("open", site.name)
          : null;
      if (Platform.isAndroid && key == null) {
        throw StateError("Missing enrollment");
      }
      enrolledClient(site, dir, key: key).dio.close(force: true);
      api = MerchantApi(
        site,
        clientFactory: (_) => enrolledClient(site, dir, key: key),
      );
    } catch (_) {
      runApp(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: Text('Till locked. Check device enrollment.')),
          ),
        ),
      );
      return;
    }
  }
  const upgrade = bool.fromEnvironment('TAUKEI_UPGRADE_HTTP');
  final journal = SqliteJournal(
    upgradeSite: mode == 'mtls' && upgrade ? site : null,
  );
  runApp(MerchantApp(register: Register(api, journal)));
}

class MerchantApp extends StatelessWidget {
  const MerchantApp({super.key, required this.register});
  final Register register;

  @override
  Widget build(BuildContext context) {
    const sizing = Size.fromHeight(54);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Tauke Merchant',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: pandan).copyWith(
          primary: pandan,
          onPrimary: Colors.white,
          surface: paper,
          onSurface: ink,
        ),
        fontFamily: 'DM Sans',
        scaffoldBackgroundColor: cream,
        dividerColor: line,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: sizing,
            textStyle: const TextStyle(
              fontFamily: 'DM Sans',
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: sizing,
            side: const BorderSide(color: pandan),
            textStyle: const TextStyle(
              fontFamily: 'DM Sans',
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
      home: RegisterScreen(key: ObjectKey(register), register: register),
    );
  }
}

String money(int sen) =>
    'RM${sen ~/ 100}.${(sen % 100).toString().padLeft(2, '0')}';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key, required this.register});
  final Register register;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final token = TextEditingController();
  Register get till => widget.register;
  static const gap = SizedBox(height: 18);
  static const small = SizedBox(height: 10);
  static const heading = TextStyle(
    fontFamily: 'Fraunces',
    fontSize: 38,
    height: 1.08,
    letterSpacing: -1.2,
    color: ink,
  );
  static const body = TextStyle(fontSize: 17, height: 1.4, color: ink);
  static const strong = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w700,
    color: ink,
  );

  @override
  void initState() {
    super.initState();
    till.open();
  }

  @override
  void dispose() {
    // The keyed screen owns the register for its full mounted lifetime.
    till.dispose();
    token.dispose();
    super.dispose();
  }

  void signIn() {
    final value = token.text;
    token.clear();
    FocusScope.of(context).unfocus();
    till.signIn(value);
  }

  Future<void> confirmResend() async {
    final resend = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Resend the saved request?'),
        content: const Text(
          'Use the original checkout and RM20 already received. Never ask for cash again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Resend original'),
          ),
        ],
      ),
    );
    if (resend == true && mounted) await till.resend();
  }

  Widget primary(String text, VoidCallback action) => FilledButton(
    onPressed: till.busy ? null : action,
    child: Text(text, textAlign: TextAlign.center),
  );

  Widget amount(String label, int sen, {bool major = false}) {
    final style = major ? strong.copyWith(fontSize: 24) : body;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          Text(label, style: style),
          Text(
            money(sen),
            style: style.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget panel(List<Widget> children) => DecoratedBox(
    decoration: BoxDecoration(
      color: paper,
      border: Border.all(color: line),
      borderRadius: BorderRadius.circular(18),
    ),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );

  Widget eyebrow(String title, {bool success = false}) => Align(
    alignment: Alignment.centerLeft,
    child: Container(
      decoration: BoxDecoration(
        color: success ? mint : sage,
        borderRadius: BorderRadius.circular(30),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
      child: Text(
        title,
        style: const TextStyle(
          color: ink,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );

  List<Widget> content() {
    final receipt = till.receipt;
    final note = till.note;
    final notice = <Widget>[
      if (note != null) ...[
        gap,
        Semantics(
          liveRegion: true,
          child: Text(
            note,
            style: body.copyWith(color: const Color(0xff843b18)),
          ),
        ),
      ],
    ];
    switch (till.view) {
      case TillView.loading:
        return [const Text('Opening till…', style: heading)];
      case TillView.signIn:
        return [
          eyebrow(till.hasHeldSale ? 'Checkout saved' : 'Cash register'),
          gap,
          Text(
            till.hasHeldSale ? 'Resume checkout' : 'Staff sign-in',
            style: heading,
          ),
          small,
          Text(
            till.hasHeldSale
                ? 'Sign in with the original cashier account. Do not take cash again.'
                : 'Use your cashier token to open the counter.',
            style: body,
          ),
          const SizedBox(height: 28),
          panel([
            const Text('Cashier token', style: strong),
            small,
            TextField(
              key: const Key('staff-token'),
              controller: token,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              enabled: !till.busy,
              onSubmitted: (_) => signIn(),
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                hintText: 'Paste staff token',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.lock_outline_rounded),
              ),
            ),
            ...notice,
            gap,
            primary('Sign in', signIn),
          ]),
        ];
      case TillView.shift:
        return [
          eyebrow('Signed in'),
          gap,
          const Text('Choose a shift', style: heading),
          small,
          const Text('One open shift for Synthetic Cashier A.', style: body),
          gap,
          panel([
            const Text('Counter 01', style: strong),
            small,
            const Text(shiftId, style: body),
            gap,
            primary('Use this shift', till.selectShift),
          ]),
        ];
      case TillView.sale:
        return [
          eyebrow('Counter 01  ·  Cash'),
          gap,
          const Text('Cash sale', style: heading),
          gap,
          panel([
            amount('Nasi Lemak Ayam', itemPrice),
            amount('+ Extra Ayam', extraPrice),
            const Divider(height: 30),
            amount('Total', total, major: true),
          ]),
          gap,
          const Text(
            'Prepare this checkout before taking any cash.',
            style: body,
          ),
          gap,
          primary('Prepare checkout', till.prepare),
        ];
      case TillView.handover:
        return [
          eyebrow('Counter 01  ·  Cash'),
          gap,
          const Text('Cash sale', style: heading),
          gap,
          panel([
            amount('Nasi Lemak Ayam', itemPrice),
            amount('+ Extra Ayam', extraPrice),
            const Divider(height: 30),
            amount('Total', total, major: true),
            small,
            amount('Expected tender', tendered),
            amount('Change due', tendered - total),
          ]),
          gap,
          const Text('Confirm once you have received RM20.00.', style: body),
          gap,
          primary('Confirm cash received', till.collect),
        ];
      case TillView.checking:
        return [
          eyebrow('Checkout saved'),
          gap,
          const Text('Checking payment', style: heading),
          small,
          const Text(
            'Do not collect cash again. This till will check the original checkout.',
            style: body,
          ),
          gap,
          panel([
            amount('Total', total, major: true),
            amount('Expected tender', tendered),
            const Divider(height: 28),
            const Text('Checkout ID', style: strong),
            small,
            SelectableText(till.checkoutId!, style: body),
          ]),
          ...notice,
          gap,
          primary('Check payment', till.check),
          if (till.canResend) ...[
            small,
            OutlinedButton(
              onPressed: confirmResend,
              child: const Text('Resend saved request'),
            ),
          ],
        ];
      case TillView.paid:
        return [
          eyebrow('Paid  ·  Cash', success: true),
          gap,
          Text('Order #${receipt!.orderNumber}', style: heading),
          small,
          Text('Business date  ·  ${receipt.businessDate}', style: body),
          gap,
          panel([
            amount('Nasi Lemak Ayam', itemPrice),
            amount('+ Extra Ayam', extraPrice),
            const Divider(height: 26),
            amount('Paid', receipt.totalSen),
            amount('Cash received', receipt.tenderedSen),
            const Divider(height: 26),
            amount('Change', receipt.changeSen, major: true),
            gap,
            const Text('Receipt ID', style: strong),
            small,
            SelectionArea(
              child: Text(
                receipt.receiptId,
                key: const Key('receipt-id'),
                style: body,
              ),
            ),
          ]),
          gap,
          if (till.changeGiven) ...[
            const Text('Change recorded. Do not give change again.'),
            primary('New sale', till.nextSale),
          ] else ...[
            const Text(
              'Verify change with the customer. If uncertain, stop and ask a manager.',
            ),
            primary('I already gave change', till.acknowledgeChange),
          ],
        ];
      case TillView.blocked:
        return [
          eyebrow('Action needed'),
          gap,
          const Text('Till locked', style: heading),
          ...notice,
          gap,
          primary('Check saved checkout', till.open),
        ];
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: till,
    builder: (context, _) => Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 14, 18, 12),
                  child: Row(
                    children: [
                      Image.asset(
                        'assets/tauke.png',
                        width: 104,
                        semanticLabel: 'Tauke',
                      ),
                      const Spacer(),
                      if (![
                        TillView.signIn,
                        TillView.blocked,
                        TillView.loading,
                      ].contains(till.view))
                        TextButton(
                          onPressed: till.busy ? null : till.signOut,
                          child: const Text('Sign out'),
                        ),
                    ],
                  ),
                ),
                if (till.busy)
                  const LinearProgressIndicator(minHeight: 3)
                else
                  const Divider(height: 3, color: line),
                Expanded(
                  child: ListView(
                    key: ValueKey(till.view),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 28,
                    ),
                    children: [
                      ...content(),
                      const SizedBox(height: 30),
                      Text(
                        'Synthetic installation ${till.api.site.name.toUpperCase()}  ·  Test only',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xff506657),
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
