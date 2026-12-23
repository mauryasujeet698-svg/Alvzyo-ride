import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_customer/customer_preferences.dart';
import 'package:quick_ride_customer/src/services_screen.dart';
import 'package:quick_ride_customer/src/home_screen.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Coordinates pasted from a pin preserve the point without a network request',() async {
    final rows=await QuickRideMaps.searchSuggestions(query:'25.88001, 81.92002',session:PlaceSearch());
    expect(rows.single.point.latitude,25.88001);
    expect(rows.single.point.longitude,81.92002);
    expect(await QuickRideMaps.searchSuggestions(query:'91, 82',session:PlaceSearch()),isEmpty);
  });
  testWidgets(
    'a network recovery burst schedules a single retry and cancels on dispose',
    (tester) async {
      final links = StreamController<List<ConnectivityResult>>();
      int retries = 0;
      final recovery = NetworkRecovery(() => retries++, changes: links.stream);
      recovery.failed();
      links.add([ConnectivityResult.none]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(retries, 0);
      links.add([ConnectivityResult.wifi]);
      links.add([ConnectivityResult.mobile]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(retries, 1);
      recovery.failed();
      recovery.dispose();
      unawaited(links.close());
      await tester.pump(const Duration(seconds: 5));
      expect(retries, 1);
    },
  );
  Map<String, dynamic> place(num n) => {
    'name': 'Place $n',
    'address': 'Address $n',
    'latitude': n,
    'longitude': 77,
  };
  test(
    'recent places survive reload, ignore damaged rows, deduplicate and reorder',
    () async {
      SharedPreferences.setMockInitialValues({
        'customer_recent_places': [
          'bad',
          for (final n in [1, 1.0, 2, 3, 4]) jsonEncode(place(n)),
        ],
      });
      await QuickRideCustomerPreferences.switchAccount('restored-customer',restored:true);
      final recents = QuickRideCustomerPreferences.recentPlaces;
      expect(recents.value.map((e) => e['latitude']), [1, 2, 3]);
      await QuickRideCustomerPreferences.addRecentPlace(place(2.000001));
      await QuickRideCustomerPreferences.addRecentPlace(place(5));
      recents.value = [];
      await QuickRideCustomerPreferences.load();
      expect(recents.value.map((e) => e['latitude']), [5, 2.000001, 1]);
      await QuickRideCustomerPreferences.switchAccount('another-customer');
      expect(recents.value,isEmpty);
      await QuickRideCustomerPreferences.switchAccount('restored-customer');
      expect(recents.value.map((e) => e['latitude']), [5, 2.000001, 1]);
    },
  );
  testWidgets(
    'GPS control and recents respond to saved changes without Clear',
    (tester) async {
      QuickRideMaps.mapWidgetOverride = (_, _) => const SizedBox();
      addTearDown(() => QuickRideMaps.mapWidgetOverride = null);
      QuickRideCustomerPreferences.recentPlaces.value = [];
      await tester.pumpWidget(const MaterialApp(home: CustomerHomeScreen()));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Use current location'), findsOneWidget);
      QuickRideCustomerPreferences.recentPlaces.value = [place(1)];
      await tester.pump();
      expect(find.text('Recent places'), findsOneWidget);
      expect(find.text('Clear'), findsNothing);
    },
  );
  testWidgets('Services offers Parcel', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CustomerServicesScreen()));
    expect(find.text('Services'), findsOneWidget);
    expect(find.text('Parcel'), findsOneWidget);
  });
}
