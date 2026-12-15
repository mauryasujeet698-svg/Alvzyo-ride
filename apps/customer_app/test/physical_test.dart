import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_customer/src/tracking_screen.dart';
import 'package:quick_ride_customer/src/cancel_reason.dart';

void main() {
  testWidgets(
    'tracking map scrolls at original height, stays mounted and pulls once',
    (tester) async {
      int pulls = 0;
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TrackingScroll(
              onRefresh: () async {
                pulls++;
              },
              map: ColoredBox(
                key: key,
                color: Colors.blue,
                child: const SizedBox.expand(),
              ),
              details: const SizedBox(height: 1200),
            ),
          ),
        ),
      );
      final map = find.byKey(key);
      final element = key.currentContext;
      expect(tester.getSize(map).height, 290);
      await tester.drag(map, const Offset(0, -420));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(map).dy, lessThan(-290));
      expect(key.currentContext, same(element));
      expect(pulls, 0);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, 1600),
      );
      await tester.pumpAndSettle();
      await tester.drag(map, const Offset(0, 350));
      await tester.pumpAndSettle();
      expect(pulls, 1);
    },
  );
  testWidgets('active trip reasons exclude pre-pickup and require selection', (
    tester,
  ) async {
    String? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                choice = await chooseCancellationReason(context, started: true);
              },
              child: const Text('Stop'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting too long'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text('Emergency'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm cancellation'));
    await tester.pumpAndSettle();
    expect(choice, 'Emergency');
  });
}
