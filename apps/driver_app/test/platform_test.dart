import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_driver/src/driver_section_screen.dart';
import 'package:quick_ride_driver/src/pickup_distance.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets('pickup distance is available before a road estimate', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: PickupDistance(approach: {'meters': 2400})),
      ),
    );
    expect(find.textContaining('To pickup · 2.4 km'), findsOneWidget);
  });
  testWidgets('manual update information has no support redirect', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Driver',
      packageName: 'com.alvzyo.ride.driver',
      version: '1.0.109',
      buildNumber: '109',
      buildSignature: '',
    );
    await tester.pumpWidget(
      const MaterialApp(home: DriverSectionScreen(section: 'updates')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Build 109'), findsOneWidget);
    expect(find.text('Direct APK distribution'), findsOneWidget);
    expect(find.textContaining('support'), findsNothing);
  });
  testWidgets('profile does not add a second sign-in action', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: DriverSectionScreen(section: 'profile')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sign in with Google'), findsNothing);
  });
}
