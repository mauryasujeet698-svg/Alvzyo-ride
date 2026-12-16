import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_customer/customer_preferences.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('saved coordinates persist through editing and deletion', () async {
    SharedPreferences.setMockInitialValues({});
    final places = QuickRideCustomerPreferences.savedPlaces;
    final first = {'name': 'Home', 'address': 'Road', 'latitude': 25.91, 'longitude': 81.99};
    await QuickRideCustomerPreferences.addSavedPlace(first);
    await QuickRideCustomerPreferences.addSavedPlace(
      {...first, 'name': 'Office', 'latitude': 26.02}, replacing: places.value.single,
    );
    await QuickRideCustomerPreferences.load();
    expect(places.value.single['latitude'], 26.02);
    expect(places.value.single['name'], 'Office');
    await QuickRideCustomerPreferences.removeSavedPlace(places.value.single);
    await QuickRideCustomerPreferences.load();
    expect(places.value, isEmpty);
  });

  test('nearby names outrank distant variants but unrelated results do not', () {
    double score(String name, double distance) => QuickRideMaps.placeScore(
      'market square',
      QuickRideSearchResult(placeId: name, name: name, address: name,
        resultType: 'shop', point: const LatLng(25, 81)), distance,
    );
    final distant = score('Market Square', 850000);
    expect(score('Market-Square Central', 3000), lessThan(distant));
    expect(score('Market Square, Central District', 155000), lessThan(distant));
    expect(score('Square Lane', 100), greaterThan(distant));
  });
}
