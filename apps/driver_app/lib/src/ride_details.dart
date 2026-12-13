import 'driver_strings.dart';
import 'package:flutter/material.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';

class RideDetails extends StatefulWidget {
  const RideDetails({super.key, required this.rideId});
  final String rideId;
  @override
  State<RideDetails> createState() => _RideDetailsState();
}

class _RideDetailsState extends State<RideDetails> {
  late Future<Map<String, dynamic>?> _request = _load();
  Future<Map<String, dynamic>?> _load() async {
    final id = QuickRideAuth.currentUser?.id;
    if (id == null) return null;
    final row = await QuickRideBackend.client
        .from('rides')
        .select(
          'id,status,created_at,pickup_address,destination_address,accepted_at,started_at,completed_at,cancelled_at,cancellation_reason,ride_mode,parcel_description,actual_distance_m,actual_duration_s,estimated_fare,final_fare,currency,vehicle_categories(name),payment_records(payment_method,status)',
        )
        .eq('driver_id', id)
        .eq('id', widget.rideId)
        .limit(5, referencedTable: 'payment_records')
        .maybeSingle();
    return QuickRideAuth.currentUser?.id == id ? row : null;
  }

  Future<void> _retry() async {
    setState(() => _request = _load());
    try {
      await _request;
    } catch (_) {
      /* Displayed below. */
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Ride details'))),
    body: FutureBuilder<Map<String, dynamic>?>(
      future: _request,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError)
          return Center(
            child: TextButton(
              onPressed: _retry,
              child: const Text('Could not load this ride. Retry'),
            ),
          );
        final ride = snapshot.data;
        if (ride == null)
          return const Center(
            child: Text('Ride unavailable for this account.'),
          );
        final fields = <String, Object?>{
          'Status': ride['status'],
          'Service': ride['parcel_description'] != null
              ? 'Parcel'
              : ride['ride_mode'],
          'Vehicle': ride['vehicle_categories']?['name'],
          'Booked': ride['created_at'],
          'Pickup': ride['pickup_address'],
          'Destination': ride['destination_address'],
          'Accepted': ride['accepted_at'],
          'Trip started': ride['started_at'],
          'Completed': ride['completed_at'],
          'Cancelled': ride['cancelled_at'],
          'Reason': ride['cancellation_reason'],
          if (ride['actual_distance_m'] != null)
            'Distance':
                '${(ride['actual_distance_m'] / 1000).toStringAsFixed(2)} km',
          if (ride['actual_duration_s'] != null)
            'Duration': Duration(
              seconds: ride['actual_duration_s'],
            ).toString().split('.').first,
          if (ride['estimated_fare'] != null)
            'Quoted fare': '${ride['currency']} ${ride['estimated_fare']}',
          if (ride['final_fare'] != null)
            'Final fare': '${ride['currency']} ${ride['final_fare']}',
          'Ride ID': widget.rideId,
        };
        return RefreshIndicator(
          onRefresh: _retry,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              for (final entry in fields.entries)
                if (entry.value != null)
                  ListTile(
                    title: Text(context.tr(entry.key)),
                    subtitle: Text(
                      [
                            'Booked',
                            'Accepted',
                            'Trip started',
                            'Completed',
                            'Cancelled',
                          ].contains(entry.key)
                          ? DateTime.parse(
                              entry.value.toString(),
                            ).toLocal().toString().split('.').first
                          : entry.value.toString().replaceAll('_', ' '),
                    ),
                  ),
              for (final payment in ride['payment_records'] ?? [])
                ListTile(
                  title: Text(context.tr('Payment')),
                  subtitle: Text(
                    [
                      payment['payment_method'],
                      payment['status'],
                    ].whereType<String>().join(' · '),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}
