import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_customer/customer_preferences.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async=>QuickRideMaps.loadDirectory(await rootBundle.loadString('assets/places.json')));
  test('Gadwara local results are selectable and stay local',(){
    for(final term in ['V-Mart','v mart','vmart','V-mar']){
      final results=QuickRideMaps.directory(term,LatLng(25.88,81.92));
      expect(results.length,2);
      expect(results.any((r)=>r.address.contains('Kutchery Road')),isTrue);
      expect(QuickRideMaps.directory(term,LatLng(26.84,80.94)),isEmpty);
    }
  });
  test('nearby shop spelling and partial names retain proximity', () {
    const row=QuickRideSearchResult(placeId:'local',point:LatLng(25.9,81.99),
        name:'V-Mart',address:'Market Road',resultType:'shop');
    for (final q in ['VMART','V - Mart','v mart','V-Mar','v‑mart']) {
      expect(QuickRideMaps.placeScore(QuickRideMaps.normalizeQuery(q),row,400),
          lessThan(QuickRideMaps.placeScore('vmart',row,90000)));
    }
    expect(QuickRideMaps.normalizeQuery('nearby railway station'),'railway station');
  });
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

  test('Place history does not leak between accounts on one device',()async{
    SharedPreferences.setMockInitialValues({});
    await QuickRideCustomerPreferences.switchAccount('first');
    final stop={'name':'Office','address':'Road','latitude':25.91,'longitude':81.99};
    await QuickRideCustomerPreferences.addSavedPlace(stop);
    await QuickRideCustomerPreferences.addRecentPlace(stop);
    await QuickRideCustomerPreferences.switchAccount('second');
    expect(QuickRideCustomerPreferences.savedPlaces.value,isEmpty);
    expect(QuickRideCustomerPreferences.recentPlaces.value,isEmpty);
    await QuickRideCustomerPreferences.switchAccount('first');
    expect(QuickRideCustomerPreferences.savedPlaces.value.single['name'],'Office');
    await QuickRideCustomerPreferences.switchAccount(null);
    expect(QuickRideCustomerPreferences.recentPlaces.value,isEmpty);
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
  test('regional result outranks a distant exact name and respects an explicit city', () {
    double score(String query, String name, String city, double metres) =>
      QuickRideMaps.placeScore(query, QuickRideSearchResult(
        placeId: city, point: null, name: name, address:city, resultType:'poi'),metres);
    expect(score('call centre','R and V Call Centre','Central',144784),
      lessThan(score('call centre','Call Centre','North',563525)));
    expect(score('call centre north','Call Centre','North',563525),
      lessThan(score('call centre north','R and V Call Centre','Central',144784)));
  });
}
