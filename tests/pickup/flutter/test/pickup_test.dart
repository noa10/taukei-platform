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
}
