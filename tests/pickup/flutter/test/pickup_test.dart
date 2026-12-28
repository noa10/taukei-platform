import 'package:pickup_lab/guest.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pickup_lab/pickup.dart';

void main() {
  testWidgets('reserve, recover pending history and cancel', (tester) async {
    final actions = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Pickup((path) async {
          actions.add(path);
          if (actions.length == 2) throw StateError('lost reply');
          return {
            'slots': [
              {'id': 'A', 'remaining': 1},
            ],
            'history': actions.length < 3
                ? []
                : [
                    {'id': '7', 'slot': 'A', 'cancelled': path == '/cancel/7'},
                  ],
          };
        }),
      ),
    );
    await tester.pumpAndSettle();
    for (final title in ['Reserve', 'Check original request', 'Cancel']) {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }
    expect(find.text('Cancelled'), findsOneWidget);
    expect(actions, [null, '/book/A', null, '/cancel/7']);
  });

  testWidgets('session loss prevents retry', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Pickup((_) async => throw SessionLost())),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Session changed'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });
  testWidgets('full slots cannot be booked', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Pickup(
          (_) async => {
            'slots': [
              {'id': 'B', 'remaining': 0},
            ],
            'history': [],
            'outcome': 'full',
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.textContaining('declined'), findsOneWidget);
  });
}
