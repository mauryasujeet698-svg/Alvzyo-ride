import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_driver/src/home_screen.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';

void main() {
  test('Completion shows the settled amount or a safe fallback', () {
    expect(completionMessage(109.5), contains('₹109.50'));
    expect(completionMessage(0), contains('₹0.00'));
    expect(completionMessage(null), contains('My Rides'));
  });
  test('Foreground suppression is specific to the visible transaction', () {
    const data = {'type': 'ride_start', 'ride_id': 'a'};
    const visible = QuickRideNotifications.alreadyVisible;
    const resumed = AppLifecycleState.resumed;
    expect(visible(data, '/ride/a', resumed), isTrue);
    expect(visible(data, '/ride/b', resumed), isFalse);
    expect(visible(data, '/ride/a', AppLifecycleState.paused), isFalse);
    expect(
      visible(
        {...data, 'notification_source': 'admin_console'},
        '/ride/a',
        resumed,
      ),
      isFalse,
    );
    expect(
      visible({...data, 'safety_event_id': 's'}, '/ride/a', resumed),
      isFalse,
    );
    QuickRideNotifications.visibleDriverRides['a'] = 'accepted';
    expect(visible(data, '/', resumed), isFalse);
    QuickRideNotifications.visibleDriverRides['a'] = 'in_progress';
    expect(visible(data, '/', resumed), isTrue);
    expect(visible({...data, 'type': 'ride_cancel'}, '/', resumed), isFalse);
    QuickRideNotifications.visibleDriverRides.clear();
    const offer = {'type': 'ride_offer', 'offer_id': 'abc'};
    expect(visible(offer, '/', resumed), isFalse);
    expect(visible(offer, '/offer/abc', resumed), isTrue);
  });
}
