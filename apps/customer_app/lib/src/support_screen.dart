import 'package:flutter/material.dart';
import 'package:quick_ride_support/quick_ride_support.dart';

class CustomerSupportScreen extends StatelessWidget {
  const CustomerSupportScreen({super.key, this.initialRideId});
  final String? initialRideId;

  @override
  Widget build(BuildContext context) =>
      AlvzyoSupportCentre(role: 'customer', initialRideId: initialRideId);
}
