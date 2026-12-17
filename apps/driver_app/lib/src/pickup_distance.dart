import 'package:flutter/material.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';

/// The offer can be accepted immediately while the road estimate resolves.
class PickupDistance extends StatefulWidget {
  const PickupDistance({super.key, required this.approach});
  final Map approach;
  @override
  State<PickupDistance> createState() => _PickupDistanceState();
}

class _PickupDistanceState extends State<PickupDistance> {
  late final Future<QuickRideRoute>? _route = const ['driver_latitude','driver_longitude','latitude','longitude'].every((field) => widget.approach[field] is num)
      ? QuickRideMaps.drivingRoute(
          origin: LatLng(
            (widget.approach['driver_latitude'] as num).toDouble(),
            (widget.approach['driver_longitude'] as num).toDouble(),
          ),
          destination: LatLng(
            (widget.approach['latitude'] as num).toDouble(),
            (widget.approach['longitude'] as num).toDouble(),
          ),
        )
      : null;
  @override
  Widget build(BuildContext context) => FutureBuilder<QuickRideRoute>(
    future: _route,
    builder: (_, snapshot) {
      final route = snapshot.data;
      final meters = route?.distanceMeters ?? widget.approach['meters'] as num;
      final eta = route == null
          ? 'straight line'
          : '~${(route.durationSeconds / 60).ceil()} min';
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'To pickup · ${(meters / 1000).toStringAsFixed(1)} km · $eta',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
    },
  );
}
