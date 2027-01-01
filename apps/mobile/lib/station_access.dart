import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'release_profile.dart';
import 'station.dart';
import 'practice_counter.dart';

enum StepView { checking, key, certificate, login, enroll, menu }

class StationAccess extends StatefulWidget {
  const StationAccess(
    this.profile, {
    super.key,
    this.ca = const String.fromEnvironment('TAUKEI_CA_DER'),
    this.practiceJournal,
  });
  final ReleaseProfile profile;
  final String ca;
  final Database? practiceJournal;
  @override
  State<StationAccess> createState() => _AccessState();
}

class _AccessState extends State<StationAccess> with WidgetsBindingObserver {
  static const setup = MethodChannel('taukei/setup');
  static const green = Color(0xff075942);
  final token = TextEditingController();
  final input = TextEditingController();
  late final station = StationClient.hardware(widget.profile);
  StepView view = StepView.checking;
  String publicKey = '';
  String message = '';
  bool busy = false;
  int generation = 0;
  List<MenuProduct> products = [];
  String staff = '';
  Database? authenticatedPracticeJournal;
  late final practiceDatabase = widget.practiceJournal == null
      ? openPracticeJournal()
      : Future.value(widget.practiceJournal!);
  Map<String, String> get site => {'site': widget.profile.installation};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    run(check);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    token.dispose();
    input.dispose();
    station.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) lock();
  }

  void lock() {
    generation++;
    token.clear();
    input.clear();
    products = [];
    staff = '';
    authenticatedPracticeJournal = null;
    busy = false;
    view = StepView.checking;
    run(check);
  }

  Future<void> check(int id) async {
    final ready = await setup.invokeMethod<bool>('ready', site);
    if (current(id)) view = ready == true ? StepView.login : StepView.key;
  }

  bool current(int id) => mounted && generation == id;

  Future<void> run(Future<void> Function(int) action) async {
    if (busy) return;
    final id = ++generation;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await action(id);
    } catch (_) {
      if (current(id)) {
        message = switch (view) {
          StepView.enroll => 'Enrollment unconfirmed. Try staff sign-in before requesting a new code.',
          StepView.login => 'Access unavailable. Check your staff token, connection and device approval.',
          StepView.certificate =>
            'Certificate refused. Check the issuing authority and device key.',
          _ => 'Device setup unavailable. Check this installation with your manager.',
        };
      }
    } finally {
      if (current(id)) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> submit(int id) async {
    final bearer = token.text.trim();
    final value = input.text.trim();
    token.clear();
    input.clear();
    switch (view) {
      case StepView.checking:
        await check(id);
      case StepView.key:
        final bytes = await setup.invokeMethod<Uint8List>('key', site);
        if (current(id) && bytes != null) {
          publicKey = base64Encode(bytes);
          view = StepView.certificate;
        }
      case StepView.certificate:
        final done = await setup.invokeMethod<bool>('install', {
          ...site,
          'host': widget.profile.origin.host,
          'ca': base64Decode(widget.ca),
          'leaf': base64Decode(value),
        });
        if (current(id) && done == true) view = StepView.enroll;
      case StepView.enroll:
        if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(value) || bearer.isEmpty) {
          message = 'Enter the owner token and 64-character enrollment code.';
          return;
        }
        await station.enroll(bearer, value);
        if (current(id)) {
          view = StepView.login;
          message = 'Device enrolled. Sign in with your staff token.';
        }
      case StepView.login:
        if (bearer.isEmpty) {
          message = 'Enter your staff token.';
          return;
        }
        if (practiceEnabled) {
          // Inspect obligations before any read-only authentication request.
          // A bound opening uses the opening scope; only an older sale with
          // no bound opening may use catalog authority for receipt recovery.
          final db = await practiceDatabase;
          final legacySale = await db.transaction(
            (txn) async =>
                (await txn.query('pending', limit: 1)).isNotEmpty &&
                (await txn.query('opening_intent', limit: 1)).isEmpty,
          );
          if (!current(id)) return;
          if (legacySale) {
            await station.menu(bearer); // authenticate outlet, discard menu
          } else {
            await station.openingScope(bearer);
          }
          if (current(id)) {
            authenticatedPracticeJournal = db;
            staff = bearer;
            products = [];
            view = StepView.menu;
          }
        } else {
          final menu = await station.menu(bearer);
          if (current(id)) {
            products = menu;
            view = StepView.menu;
          }
        }
      case StepView.menu:
        lock();
    }
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool secret = true,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      controller: controller,
      enabled: !busy,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      maxLength: secret ? 8192 : 24000,
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        border: const OutlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final accessGeneration = generation;
    final (title, detail, action) = switch (view) {
      StepView.checking => (
        'Checking till',
        'Verifying device setup.',
        'Retry',
      ),
      StepView.key => (
        'Set up this till',
        widget.ca.isEmpty
            ? 'Ask your manager for a build configured with your outlet certificate authority.'
            : 'Create a hardware-backed key on this device. Your manager will use its public key to issue a certificate.',
        'Get device key',
      ),
      StepView.certificate => (
        'Link your device',
        'Share the public key with your manager. Paste the signed device certificate below.',
        'Verify certificate',
      ),
      StepView.enroll => (
        'Approve this till',
        'Use the one-time code issued for this device.',
        'Enroll device',
      ),
      StepView.login => (
        'Staff sign-in',
        'Use your staff token to check the outlet menu.',
        'View menu',
      ),
      StepView.menu =>
        practiceEnabled
            ? ('Practice sale', 'Play money only · MYR', 'Sign out')
            : ('Outlet menu', 'Read only · Prices in MYR', 'Sign out'),
    };
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        fontFamily: 'DM Sans',
        colorScheme: ColorScheme.fromSeed(seedColor: green, primary: green),
        scaffoldBackgroundColor: const Color(0xfffaf7ed),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 54),
            textStyle: const TextStyle(
              fontFamily: 'DM Sans',
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(),
        ),
      ),
      home: Scaffold(
        appBar: view == StepView.menu
            ? AppBar(
                backgroundColor: green,
                foregroundColor: Colors.white,
                title: Text(
                  'Taukei · ${widget.profile.installation}',
                  style: const TextStyle(fontFamily: 'Fraunces'),
                ),
                actions: [
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    onPressed: lock,
                    icon: const Icon(Icons.logout),
                    label: const Text('Sign out'),
                  ),
                ],
              )
            : null,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  if (view != StepView.menu) ...[
                    const Row(
                      children: [
                        Icon(Icons.storefront_rounded, color: green, size: 32),
                        SizedBox(width: 10),
                        Text(
                          'Taukei',
                          style: TextStyle(
                            fontFamily: 'Fraunces',
                            fontSize: 28,
                            color: green,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 32),
                    Text(
                      widget.profile.installation.toUpperCase(),
                      style: const TextStyle(
                        color: green,
                        letterSpacing: 2,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(widget.profile.origin.host),
                    const Divider(height: 40),
                  ],
                  Text(
                    title,
                    style: const TextStyle(
                      fontFamily: 'Fraunces',
                      fontSize: 34,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    detail,
                    style: const TextStyle(fontSize: 16, height: 1.45),
                  ),
                  const SizedBox(height: 24),
                  if (view == StepView.certificate) ...[
                    SelectableText(
                      publicKey,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: publicKey)),
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy public key'),
                    ),
                    field(
                      'Device certificate (Base64 DER)',
                      input,
                      secret: false,
                    ),
                  ],
                  if (view == StepView.login) field('Staff token', token),
                  if (view == StepView.enroll) ...[
                    field('Owner token', token),
                    field('Enrollment code', input),
                  ],
                  if (message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Semantics(liveRegion: true, child: Text(message)),
                    ),
                  if (busy)
                    const LinearProgressIndicator()
                  else if (view != StepView.menu &&
                      (view != StepView.key || widget.ca.isNotEmpty))
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 54),
                      ),
                      onPressed: () => run(submit),
                      child: Text(action),
                    ),
                  if (!busy &&
                      (view == StepView.login || view == StepView.enroll))
                    TextButton(
                      onPressed: () {
                        token.clear();
                        input.clear();
                        setState(() {
                          message = '';
                          view = view == StepView.login
                              ? StepView.enroll
                              : StepView.login;
                        });
                      },
                      child: Text(
                        view == StepView.login
                            ? 'Complete device enrollment'
                            : 'Already enrolled? Sign in',
                      ),
                    ),
                  if (view == StepView.menu && practiceEnabled)
                    PracticeCounter(
                      station,
                      staff,
                      products,
                      key: ValueKey(accessGeneration),
                      journal: authenticatedPracticeJournal,
                      isCurrent: () =>
                          current(accessGeneration) && view == StepView.menu,
                    )
                  else if (view == StepView.menu && products.isEmpty)
                    const Text('No items available'),
                  if (!practiceEnabled)
                    for (final product in products)
                      Card(
                        color: Colors.white,
                        elevation: 0,
                        child: Column(
                          children: [
                            ListTile(
                              title: Text(
                                product.item.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              subtitle: Text(product.category),
                              trailing: Text(money(product.item.price)),
                            ),
                            for (final option in product.options)
                              ListTile(
                                dense: true,
                                leading: const Icon(Icons.add, size: 16),
                                title: Text(option.name),
                                trailing: Text(money(option.price)),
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
}
