import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:quick_ride_driver/main.dart';
import 'package:quick_ride_driver/src/home_screen.dart';
import 'package:quick_ride_driver/src/driver_history.dart';

void main() {
  testWidgets('tab changes preserve Home and map elements', (tester) async {
    const key = ValueKey('persistent map');
    QuickRideMaps.mapWidgetOverride = (_, _) => const SizedBox(key: key);
    addTearDown(() => QuickRideMaps.mapWidgetOverride = null);
    await tester.pumpWidget(const QuickRideDriverApp());
    await tester.pumpAndSettle();
    final home = tester.state(find.byType(DriverHomeScreen));
    final map = tester.element(find.byKey(key));
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Driver profile'), findsOneWidget);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(DriverHomeScreen)), same(home));
    expect(tester.element(find.byKey(key)), same(map));
  });
  test(
    'server history works without push and merges one announcement only once',
    () {
      final rows = [
        <String, dynamic>{
          'kind': 'announcement',
          'ref': 'A',
          'occurred_at': '2026-12-01T00:00:00Z',
        },
      ];
      expect(mergeHistory(rows, []), rows);
      expect(
        mergeHistory(rows, [
          {
            'data': {'announcement_id': 'A'},
          },
        ]),
        rows,
      );
    },
  );
}
