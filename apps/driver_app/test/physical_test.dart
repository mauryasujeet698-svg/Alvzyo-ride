import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_driver/src/driver_strings.dart';
import 'package:quick_ride_driver/src/driver_theme.dart';
import 'package:quick_ride_driver/src/driver_bottom_navigation.dart';
import 'package:quick_ride_driver/src/navigation_screen.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('reject stale, future and inaccurate fixes', () {
    Position sample(int seconds, double accuracy) => Position(
      longitude: 81,
      latitude: 25,
      timestamp: DateTime.now().subtract(Duration(seconds: seconds)),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    expect(QuickRideMaps.validFix(sample(1, 6)), isTrue);
    for (final fix in [
      sample(30, 3),
      sample(-15, 3),
      sample(1, 400),
      sample(1, 0),
    ]) {
      expect(QuickRideMaps.validFix(fix), isFalse);
    }
  });
  test('external maps uses latitude then longitude', () {
    final uri = directionsUri(const LatLng(26.85, 80.94));
    expect(uri.queryParameters['destination'], '26.85,80.94');
    expect(uri.queryParameters['dir_action'], 'navigate');
  });
  testWidgets('language updates live and restores from preferences', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: DriverLanguage(
          child: const Scaffold(
            bottomNavigationBar: DriverBottomNavigationBar(currentIndex: 0),
          ),
        ),
      ),
    );
    expect(find.text('Home'), findsOneWidget);
    await DriverThemeController.setLanguage('hi');
    await tester.pumpAndSettle();
    expect(find.text('होम'), findsOneWidget);
    DriverThemeController.language.value = 'en';
    await DriverThemeController.restore();
    await tester.pumpAndSettle();
    expect(DriverThemeController.language.value, 'hi');
    expect(tester.element(find.text('होम')).tr('Fallback'), 'Fallback');
  });
}
