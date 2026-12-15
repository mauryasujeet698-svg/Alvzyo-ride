import 'package:geolocator/geolocator.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';

/// Home and turn guidance can overlap during navigation transitions.
class DriverLocation {
  static DateTime? _last;
  static int _still = 0;
  static Future<void> publish(Position position, {required bool active}) async {
    final now = DateTime.now();
    _still = !active && position.speed >= 0 && position.speed < 0.8
        ? _still + 1
        : 0;
    final seconds = active ? 5 : (_still >= 3 ? 20 : 10);
    if (_last != null &&
        now.difference(_last!) < Duration(milliseconds: seconds * 1000 - 400))
      return;
    _last = now;
    try {
      await QuickRideBackend.invoke(
        'driver-ride-actions',
        body: {
          'action': 'update_location',
          'longitude': position.longitude,
          'latitude': position.latitude,
          'accuracyM': position.accuracy,
          'speedMps': position.speed,
          'headingDegrees': position.heading,
          'recordedAt': position.timestamp.toUtc().toIso8601String(),
        },
      );
    } catch (_) {
      if (_last == now) _last = null;
      rethrow;
    }
  }
}
