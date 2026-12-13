import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'admin_navigation_drawer.dart';
import 'admin_bottom_navigation.dart';
import 'admin_access.dart';

class AdminHomeScreen extends StatefulWidget {
  const AdminHomeScreen({super.key, this.section});
  final String? section;
  @override
  State<AdminHomeScreen> createState() => _AdminHomeScreenState();
}

class _AdminHomeScreenState extends State<AdminHomeScreen> {
  final areaName = TextEditingController();
  final city = TextEditingController();
  final state = TextEditingController();
  final pin = TextEditingController();
  final subscriptionAmount = TextEditingController(text: '0');
  final commissionPercent = TextEditingController(text: '0');
  final categoryCode = TextEditingController();
  final categoryName = TextEditingController();
  final baseFare = TextEditingController();
  final perKmRate = TextEditingController();
  final perMinuteRate = TextEditingController(text: '0');
  final minimumFare = TextEditingController();
  final bookingFee = TextEditingController(text: '0');
  final fareMultiplier = TextEditingController(text: '1');

  String model = 'subscription';
  String period = 'day';
  String? selectedAreaId;
  int? selectedCategoryId;
  int? selectedPincodeId;
  List<Map<String, dynamic>> vehicleCategories = [];
  List<Map<String, dynamic>> fareConfigs = [];
  Map<String, dynamic>? directory;
  bool busy = false;
  String? errorText;
  StreamSubscription<dynamic>? _authSubscription;

  bool _hasAdminAccess = false;
  bool _signInBusy = false;

  @override
  void initState() {
    super.initState();
    if (QuickRideBackend.isInitialized) {
      unawaited(_refreshAdminAccess());
      _authSubscription = QuickRideAuth.authStateChanges.listen((_) {
        if (!mounted) return;
        unawaited(_refreshAdminAccess());
      });
    }
  }

  @override
  void dispose() {
    areaName.dispose();
    city.dispose();
    state.dispose();
    pin.dispose();
    subscriptionAmount.dispose();
    commissionPercent.dispose();
    categoryCode.dispose();
    categoryName.dispose();
    baseFare.dispose();
    perKmRate.dispose();
    perMinuteRate.dispose();
    minimumFare.dispose();
    bookingFee.dispose();
    fareMultiplier.dispose();
    _authSubscription?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> _asRows(dynamic value) {
    if (value is List) {
      return value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false);
    }
    if (value is Map) {
      return [Map<String, dynamic>.from(value)];
    }
    return const [];
  }

  Future<void> _refreshAdminAccess() async {
    bool allowed = false;
    try {
      allowed = await AdminAccess.verify();
    } catch (error) {
      if (mounted)
        setState(
          () => errorText =
              'Admin authorization could not be checked. Check your connection and retry.',
        );
      return;
    }
    if (!mounted) return;
    setState(() {
      _hasAdminAccess = allowed;
      if (!allowed) {
        directory = null;
        selectedAreaId = null;
        selectedPincodeId = null;
      }
    });
    if (allowed && directory == null && !busy) unawaited(load());
  }

  Future<void> _signIn() async {
    if (_signInBusy) return;
    if (!QuickRideBackend.isInitialized) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Alvzyo sign-in service is not initialized. Check the connection and app configuration.',
          ),
        ),
      );
      return;
    }
    setState(() => _signInBusy = true);
    try {
      await AdminAccess.signIn();
    } catch (error) {
      if (mounted) {
        final details = error.toString();
        final safeDetails = details.length > 180
            ? details.substring(0, 180)
            : details;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Google sign-in failed: $safeDetails')),
        );
      }
    } finally {
      if (mounted) setState(() => _signInBusy = false);
    }
  }

  Future<Map<String, dynamic>> call(
    String action, [
    Map<String, dynamic> extra = const {},
  ]) async {
    final result = await QuickRideBackend.invoke(
      'admin-service-areas',
      body: {'action': action, ...extra},
    );
    return Map<String, dynamic>.from(result.data as Map);
  }

  Future<void> run(Future<void> Function() task) async {
    setState(() {
      busy = true;
      errorText = null;
    });
    try {
      await task();
    } catch (error) {
      if (mounted) {
        final details = error
            .toString()
            .replaceFirst('FunctionException', '')
            .trim();
        errorText =
            'Admin request failed: ${details.length > 160 ? details.substring(0, 160) : details}';
        setState(() {});
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> load() async {
    await run(loadWithoutBusy);
  }

  Future<void> loadWithoutBusy() async {
    final failed = <String>[];
    Future<Map<String, dynamic>?> loadPart(String action) async {
      try {
        return await call(action);
      } catch (_) {
        failed.add(action);
        return null;
      }
    }

    final results = await Future.wait([
      loadPart('list'),
      loadPart('list_vehicle_categories'),
      loadPart('list_fare_configs'),
    ]);
    if (results[0] == null) {
      throw StateError('The service-area directory could not be loaded.');
    }
    directory = results[0];
    if (results[1] != null) {
      vehicleCategories =
          (results[1]!['vehicle_categories'] as List<dynamic>? ?? [])
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
    }
    if (results[2] != null) {
      fareConfigs = (results[2]!['fare_configs'] as List<dynamic>? ?? [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    }
    if (failed.isNotEmpty) {
      errorText =
          'Some area settings could not load: ${failed.join(', ')}. The available sections are still usable.';
    }
    final areas = directory?['service_areas'] as List<dynamic>? ?? [];
    if (selectedAreaId == null && areas.isNotEmpty) {
      selectedAreaId = areas.first['id'].toString();
    }
    final selectedAreaRows = areas
        .where((item) => item['id'].toString() == selectedAreaId)
        .toList();
    final pincodeRows = selectedAreaRows.isEmpty
        ? <dynamic>[]
        : (selectedAreaRows.first['service_area_pincodes'] as List<dynamic>? ??
              []);
    final selectedPincodeStillExists = pincodeRows.any(
      (item) => (item['id'] as num).toInt() == selectedPincodeId,
    );
    if (widget.section != 'fares' && !selectedPincodeStillExists) {
      selectedPincodeId = pincodeRows.isEmpty
          ? null
          : (pincodeRows.first['id'] as num).toInt();
    }
    final activeCategories = vehicleCategories.where(
      (item) => item['is_active'] == true,
    );
    if (widget.section != 'fares' &&
        !activeCategories.any((item) => item['id'] == selectedCategoryId)) {
      selectedCategoryId = activeCategories.isEmpty
          ? null
          : (activeCategories.first['id'] as num).toInt();
    }
    if (mounted) setState(() {});
  }

  Future<void> createVehicleCategory() async {
    if (categoryCode.text.trim().isEmpty || categoryName.text.trim().isEmpty) {
      setState(() => errorText = 'Enter a category code and display name.');
      return;
    }
    await run(() async {
      final result = await call('create_vehicle_category', {
        'code': categoryCode.text.trim().toLowerCase(),
        'name': categoryName.text.trim(),
      });
      selectedCategoryId = (result['vehicle_category']['id'] as num).toInt();
      categoryCode.clear();
      categoryName.clear();
      await loadWithoutBusy();
    });
  }

  Future<void> setVehicleCategoryActive(int id, bool active) async {
    await run(() async {
      await call('set_vehicle_category_active', {
        'categoryId': id,
        'isActive': active,
      });
      await loadWithoutBusy();
    });
  }

  double _fareValue(TextEditingController controller, String label) {
    final value = double.tryParse(controller.text.trim());
    if (value == null || !value.isFinite) {
      throw StateError('Enter a valid $label.');
    }
    return value;
  }

  Future<void> _editDispatchConfig(Map<String, dynamic> pincode) async {
    final configs = _asRows(pincode['service_area_dispatch_configs']);
    final current = configs.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(configs.first as Map);
    const defaults = <String, int>{
      'initial_radius_m': 2000,
      'max_radius_m': 15000,
      'radius_step_m': 2000,
      'offer_batch_size': 5,
      'offer_ttl_seconds': 15,
      'location_max_age_seconds': 45,
      'chain_pickup_distance_m': 1500,
      'chain_offer_ttl_seconds': 90,
    };
    const labels = <String, String>{
      'initial_radius_m': 'Legacy initial radius (m)',
      'max_radius_m': 'Legacy maximum radius (m)',
      'radius_step_m': 'Legacy step (m)',
      'offer_batch_size': 'Drivers offered at a time',
      'offer_ttl_seconds': 'Ride offer expiry (seconds)',
      'location_max_age_seconds': 'Maximum GPS fix age (seconds)',
      'chain_pickup_distance_m': 'Next-ride pickup distance (metres)',
      'chain_offer_ttl_seconds': 'Next-ride offer expiry (seconds)',
    };
    final fields = <String, TextEditingController>{
      for (final entry in defaults.entries)
        entry.key: TextEditingController(
          text: (current[entry.key] ?? entry.value).toString(),
        ),
    };

    try {
      final save = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Dispatch settings · ${pincode['pincode']}'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.timer_outlined),
                    title: Text('Automatic search'),
                    subtitle: Text(
                      'The server expands the search every five seconds up to 10 km. Passenger trips over 30 km can reach 15 km. Legacy radius fields do not override this schedule.',
                    ),
                  ),
                  ...fields.entries
                      .where((entry) => !entry.key.endsWith('ttl_seconds'))
                      .map((entry) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: TextField(
                            controller: entry.value,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: labels[entry.key],
                            ),
                          ),
                        );
                      }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Save dispatch settings'),
            ),
          ],
        ),
      );
      if (save != true) return;

      final values = <String, int>{};
      for (final entry in fields.entries) {
        final value = int.tryParse(entry.value.text.trim());
        if (value == null) {
          throw StateError('Enter a whole number for ${labels[entry.key]}.');
        }
        values[entry.key] = value;
      }
      bool within(String key, int min, int max) =>
          values[key]! >= min && values[key]! <= max;
      if (!within('initial_radius_m', 100, 50000) ||
          !within('max_radius_m', 100, 100000) ||
          values['max_radius_m']! < values['initial_radius_m']! ||
          !within('radius_step_m', 100, 25000) ||
          !within('offer_batch_size', 1, 50) ||
          !within('offer_ttl_seconds', 5, 180) ||
          !within('location_max_age_seconds', 5, 600) ||
          !within('chain_pickup_distance_m', 100, 15000) ||
          !within('chain_offer_ttl_seconds', 10, 600)) {
        throw StateError(
          'One or more dispatch settings are outside the permitted range. Check the values and try again.',
        );
      }

      await run(() async {
        await call('set_dispatch_config', {
          'pincodeId': (pincode['id'] as num).toInt(),
          ...values,
        });
        await loadWithoutBusy();
      });
    } catch (error) {
      if (mounted)
        setState(() => errorText = 'Admin request failed. Please try again.');
    } finally {
      for (final controller in fields.values) {
        controller.dispose();
      }
    }
  }

  static const _sections = {
    'add': 'Add New Pincode',
    'areas': 'Manage Service Areas',
    'fares': 'Publish or Update Fare',
    'vehicles': 'Services',
    'dispatch': 'Commercial Model and Dispatch Settings',
    'history': 'Fare Configuration History',
  };

  static const _fareLabels = {
    'base_fare': 'Base fare',
    'per_km_rate': 'Rate per kilometre',
    'per_minute_rate': 'Rate per minute',
    'minimum_fare': 'Minimum fare',
    'booking_fee': 'Booking fee',
    'multiplier': 'Fare multiplier',
  };

  String _pinSearch = '';
  bool _activePinsOnly = false;
  bool _copyFares = false;
  int? _sourcePincode;

  List<Map<String, dynamic>> get _pincodes =>
      _asRows(directory?['service_areas'])
          .expand(
            (area) => _asRows(
              area['service_area_pincodes'],
            ).map((item) => {...item, 'service_area_id': area['id']}),
          )
          .toList();

  bool _currentFare(Map<String, dynamic> fare) {
    final now = DateTime.now();
    final from = DateTime.tryParse(fare['valid_from']?.toString() ?? '');
    final until = DateTime.tryParse(fare['valid_until']?.toString() ?? '');
    return fare['is_active'] == true &&
        from != null &&
        !from.isAfter(now) &&
        (until == null || until.isAfter(now));
  }

  Map<String, dynamic>? _fareFor(int? pincode, int? category) {
    return fareConfigs
        .where(
          (fare) =>
              fare['pincode_id'] == pincode &&
              fare['vehicle_category_id'] == category &&
              _currentFare(fare),
        )
        .firstOrNull;
  }

  List<Map<String, dynamic>> _enabledVehicles(int? pincode) {
    final item = _pincodes.where((pin) => pin['id'] == pincode).firstOrNull;
    final mappings = _asRows(item?['service_area_pincode_vehicles']);
    return vehicleCategories
        .where(
          (vehicle) =>
              vehicle['is_active'] == true &&
              mappings.any(
                (map) =>
                    map['is_enabled'] == true &&
                    map['vehicle_category_id'] == vehicle['id'],
              ),
        )
        .toList();
  }

  void _loadSelectedFare() {
    final current = _fareFor(selectedPincodeId, selectedCategoryId);
    final fields = [
      baseFare,
      perKmRate,
      perMinuteRate,
      minimumFare,
      bookingFee,
      fareMultiplier,
    ];
    for (final (index, key) in _fareLabels.keys.indexed) {
      fields[index].text =
          current?[key]?.toString() ?? (key == 'multiplier' ? '1' : '');
    }
  }

  Future<void> saveFareConfig() async {
    await run(() async {
      final pincodeId = selectedPincodeId;
      final categoryId = selectedCategoryId;
      if (pincodeId == null || categoryId == null)
        throw StateError('Select a pincode and an enabled vehicle.');
      final fare = {
        'vehicle_category_id': categoryId,
        'base_fare': _fareValue(baseFare, 'base fare'),
        'per_km_rate': _fareValue(perKmRate, 'per-kilometre rate'),
        'per_minute_rate': _fareValue(perMinuteRate, 'per-minute rate'),
        'minimum_fare': _fareValue(minimumFare, 'minimum fare'),
        'booking_fee': _fareValue(bookingFee, 'booking fee'),
        'multiplier': _fareValue(fareMultiplier, 'fare multiplier'),
      };
      if (!mounted) return;
      final pincode = _pincodes.firstWhere(
        (pin) => pin['id'] == pincodeId,
      )['pincode'];
      final vehicle = vehicleCategories.firstWhere(
        (vehicle) => vehicle['id'] == categoryId,
      )['name'];
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Publish fare for $pincode'),
          content: Text(
            [
              vehicle,
              for (final field in _fareLabels.entries)
                '${field.value} · ${fare[field.key]}',
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Back'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Confirm and publish'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await call('publish_pincode_fares', {
        'pincodeId': pincodeId,
        'fares': [fare],
      });
      await loadWithoutBusy();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Pincode fare published. Existing ride quotes are preserved.',
            ),
          ),
        );
    });
  }

  Future<List<Map<String, dynamic>>?> _prepareNewPincodeFares() async {
    final enabled = vehicleCategories
        .where((vehicle) => vehicle['is_active'] == true)
        .toList();
    if (enabled.isEmpty) throw StateError('Enable a vehicle category first.');
    if (_copyFares && _sourcePincode == null)
      throw StateError('Select a pincode to copy fares from.');
    final chosen = <int, Map<String, TextEditingController>>{};
    for (final vehicle in enabled) {
      final id = (vehicle['id'] as num).toInt();
      final source = _copyFares ? _fareFor(_sourcePincode, id) : null;
      chosen[id] = {
        for (final field in _fareLabels.keys)
          field: TextEditingController(
            text:
                source?[field]?.toString() ??
                (field == 'multiplier' ? '1' : ''),
          ),
      };
    }
    try {
      final form = GlobalKey<FormState>();
      return await showDialog<List<Map<String, dynamic>>>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Vehicle fares for ${pin.text.trim()}'),
          content: SizedBox(
            width: 420,
            child: Form(
              key: form,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final vehicle in enabled) ...[
                      const SizedBox(height: 14),
                      Text(
                        vehicle['name'].toString(),
                        style: Theme.of(dialog).textTheme.titleMedium,
                      ),
                      for (final field in _fareLabels.entries)
                        TextFormField(
                          controller:
                              chosen[(vehicle['id'] as num)
                                  .toInt()]![field.key],
                          decoration: InputDecoration(labelText: field.value),
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          validator: (text) {
                            final value = double.tryParse(text?.trim() ?? '');
                            if (value == null || !value.isFinite || value < 0)
                              return 'Enter a valid amount';
                            if (field.key == 'multiplier' &&
                                (value < 0.1 || value > 10))
                              return 'Enter 0.1 to 10';
                            return null;
                          },
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState?.validate() != true) return;
                Navigator.pop(dialog, [
                  for (final item in chosen.entries)
                    <String, dynamic>{
                      'vehicle_category_id': item.key,
                      for (final field in item.value.entries)
                        field.key: double.parse(field.value.text.trim()),
                    },
                ]);
              },
              child: const Text('Save pincode and fares'),
            ),
          ],
        ),
      );
    } finally {
      for (final group in chosen.values) {
        for (final controller in group.values) {
          controller.dispose();
        }
      }
    }
  }

  Future<void> createArea() async {
    await run(() async {
      final result = await call('create_service_area', {
        'name': areaName.text.trim(),
        'city': city.text.trim(),
        'state': state.text.trim(),
      });
      selectedAreaId = result['service_area']['id'].toString();
      await loadWithoutBusy();
    });
  }

  Future<void> activateArea(int id, bool active) async {
    await run(() async {
      await call('set_service_area_active', {
        'serviceAreaId': id,
        'isActive': active,
      });
      await loadWithoutBusy();
    });
  }

  Future<void> savePincode() async {
    await run(() async {
      if (selectedAreaId == null)
        throw StateError('Create or select a service area.');
      if (!RegExp(r'^[1-9][0-9]{5}$').hasMatch(pin.text.trim())) {
        throw StateError('Enter a valid six-digit pincode.');
      }
      if (_pincodes.any(
        (pincode) => pincode['pincode'].toString() == pin.text.trim(),
      )) {
        throw StateError(
          'This pincode already exists. Use Manage Service Areas.',
        );
      }
      final fares = await _prepareNewPincodeFares();
      if (fares == null) return;
      final created = await call('create_pincode', {
        'serviceAreaId': int.parse(selectedAreaId!),
        'pincode': pin.text.trim(),
      });
      final pincode = Map<String, dynamic>.from(created['pincode'] as Map);
      final pincodeId = (pincode['id'] as num).toInt();
      selectedPincodeId = pincodeId;
      final config = <String, dynamic>{
        'pincodeId': pincodeId,
        'businessModel': model,
      };
      if (model == 'subscription' || model == 'hybrid') {
        config['subscriptionAmount'] = double.parse(
          subscriptionAmount.text.trim(),
        );
        config['subscriptionPeriod'] = period;
      }
      if (model == 'commission' || model == 'hybrid') {
        config['commissionPercent'] = double.parse(
          commissionPercent.text.trim(),
        );
      }
      await call('configure_commercial', config);
      await call('publish_pincode_fares', {
        'pincodeId': pincodeId,
        'fares': fares,
      });

      await loadWithoutBusy();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Pincode, commercial model and vehicle fares saved. Activate booking under Manage Service Areas.',
            ),
          ),
        );
      }
    });
  }

  Future<void> _editCommercial(Map<String, dynamic> pincode) async {
    final current = _asRows(
      pincode['service_area_commercial_configs'],
    ).where((row) => row['is_active'] == true).lastOrNull;
    var business = current?['business_model']?.toString() ?? 'commission';
    var billing = current?['subscription_period']?.toString() ?? 'month';
    final amount = TextEditingController(
      text: current?['subscription_amount']?.toString() ?? '0',
    );
    final percent = TextEditingController(
      text: current?['commission_percent']?.toString() ?? '0',
    );
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text('Commercial model · ${pincode['pincode']}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: business,
                    decoration: const InputDecoration(
                      labelText: 'Business model',
                    ),
                    items: ['commission', 'subscription', 'hybrid']
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(value),
                          ),
                        )
                        .toList(),
                    onChanged: (value) =>
                        update(() => business = value ?? business),
                  ),
                  if (business != 'commission') ...[
                    TextField(
                      controller: amount,
                      decoration: const InputDecoration(
                        labelText: 'Subscription amount (₹)',
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: billing,
                      items: ['day', 'week', 'month', 'year']
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(value),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          update(() => billing = value ?? billing),
                    ),
                  ],
                  if (business != 'subscription')
                    TextField(
                      controller: percent,
                      decoration: const InputDecoration(
                        labelText: 'Commission percent',
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true) return;
      await run(() async {
        await call('configure_commercial', {
          'pincodeId': pincode['id'],
          'businessModel': business,
          if (business != 'commission')
            'subscriptionAmount': _fareValue(amount, 'subscription amount'),
          if (business != 'commission') 'subscriptionPeriod': billing,
          if (business != 'subscription')
            'commissionPercent': _fareValue(percent, 'commission percent'),
        });
        await loadWithoutBusy();
      });
    } finally {
      amount.dispose();
      percent.dispose();
    }
  }

  Future<void> _configureSharedAuto(Map<String, dynamic> pincode) async {
    final configRows = _asRows(pincode['shared_auto_configs']);
    final current = configRows.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(configRows.first as Map);
    final seatCapacity = TextEditingController(
      text: (current['seat_capacity'] ?? 3).toString(),
    );
    final maxDetour = TextEditingController(
      text: (current['max_detour_percent'] ?? 40).toString(),
    );
    final maxExtraMinutes = TextEditingController(
      text: (current['max_extra_minutes'] ?? 15).toString(),
    );
    final fareSharePercent = TextEditingController(
      text: (current['fare_share_percent_per_seat'] ?? 35).toString(),
    );
    var enabled = current['is_enabled'] == true;
    try {
      final save = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text('Shared Auto · ${pincode['pincode']}'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: enabled,
                      title: const Text('Enable Shared Auto'),
                      subtitle: const Text(
                        'Auto only. Private rides remain available independently.',
                      ),
                      onChanged: (value) =>
                          setDialogState(() => enabled = value),
                    ),
                    TextField(
                      controller: seatCapacity,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Maximum passengers per Auto',
                        helperText:
                            'Hard maximum: 3 passengers across all bookings.',
                      ),
                    ),
                    TextField(
                      controller: maxDetour,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Maximum passenger route detour (%)',
                      ),
                    ),
                    TextField(
                      controller: maxExtraMinutes,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Maximum extra travel time (minutes)',
                      ),
                    ),
                    TextField(
                      controller: fareSharePercent,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Fare share per passenger (%)',
                        helperText:
                            'Applied to the private fare estimate for each booking.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save settings'),
              ),
            ],
          ),
        ),
      );
      if (save != true) return;
      final capacity = int.tryParse(seatCapacity.text.trim());
      final detour = double.tryParse(maxDetour.text.trim());
      final extra = int.tryParse(maxExtraMinutes.text.trim());
      final fareShare = double.tryParse(fareSharePercent.text.trim());
      if (capacity == null ||
          detour == null ||
          extra == null ||
          fareShare == null) {
        throw StateError(
          'Enter valid numeric values for every Shared Auto setting.',
        );
      }
      await run(() async {
        await call('configure_shared_auto', {
          'pincodeId': (pincode['id'] as num).toInt(),
          'isEnabled': enabled,
          'seatCapacity': capacity,
          'maxDetourPercent': detour,
          'maxExtraMinutes': extra,
          'fareSharePercentPerSeat': fareShare,
        });
        await loadWithoutBusy();
      });
    } finally {
      seatCapacity.dispose();
      maxDetour.dispose();
      maxExtraMinutes.dispose();
      fareSharePercent.dispose();
    }
  }

  Future<void> setPincodeVehicleEnabled(
    int pincodeId,
    int categoryId,
    bool enabled,
  ) async {
    await run(() async {
      await call('set_pincode_vehicle_enabled', {
        'pincodeId': pincodeId,
        'categoryId': categoryId,
        'isEnabled': enabled,
      });
      await loadWithoutBusy();
    });
  }

  Future<void> _parcel(bool enabled, [Map<String, dynamic>? mapping]) async {
    var fare = mapping?['parcel_fare']?.toString() ?? '';
    if (enabled && mapping != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Parcel delivery fare'),
          content: TextFormField(
            initialValue: fare,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (value) => fare = value,
            decoration: const InputDecoration(
              labelText: 'Flat fare per delivery (₹)',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Publish'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await run(() async {
      await call('configure_parcel', {
        'scope': mapping == null ? 'global' : 'vehicle',
        'mappingId': mapping?['id'],
        'enabled': enabled,
        'fare': num.tryParse(fare),
      });
      await loadWithoutBusy();
    });
  }

  Future<void> _editPin(Map<String, dynamic> pin, bool archive) async {
    var label = pin['label']?.toString() ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          archive ? 'Archive ${pin['pincode']}?' : 'Edit ${pin['pincode']}',
        ),
        content: archive
            ? const Text(
                'New bookings will stop. Rides, payments and financial history will be preserved.',
              )
            : TextFormField(
                initialValue: label,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'Area label'),
                onChanged: (value) => label = value,
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(archive ? 'Archive' : 'Save'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await run(() async {
      await call(archive ? 'archive_pincode' : 'edit_pincode', {
        'pincodeId': pin['id'],
        'label': label.trim(),
      });
      await loadWithoutBusy();
    });
  }

  Future<void> setPincodeActive(int id, bool active) async {
    await run(() async {
      await call('set_pincode_active', {'pincodeId': id, 'isActive': active});
      await loadWithoutBusy();
    });
  }

  Widget _previewTile(
    IconData icon,
    String title,
    String description, {
    required String route,
  }) => Card(
    child: ListTile(
      leading: CircleAvatar(child: Icon(icon)),
      title: Text(title),
      subtitle: Text(description),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push(route),
    ),
  );

  Widget _previewScreen() {
    final colors = Theme.of(context).colorScheme;
    final signedIn = QuickRideAuth.currentUser != null;
    return Scaffold(
      drawer: const AdminNavigationDrawer(),
      appBar: AppBar(
        title: const Text('Admin'),
        actions: [
          IconButton(
            tooltip: 'Sign in',
            onPressed: _signInBusy ? null : _signIn,
            icon: const Icon(Icons.login),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text(
            'Platform control centre',
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            signedIn
                ? 'This Google account is signed in, but Supabase has not granted it the Admin role. Sign out and use the configured administrator account, or ask an existing administrator to authorize this account.'
                : 'Explore the management areas before connecting your administrator account.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 14),
          Card(
            color: colors.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.visibility_outlined,
                    color: colors.onSecondaryContainer,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      signedIn
                          ? 'Access denied · Read only\n'
                                'This account is authenticated but is not assigned the admin role in Supabase. Live management data remains protected.'
                          : 'Preview mode · Read only\n'
                                'No real drivers, rides, service areas or financial '
                                'figures are shown here. Connect the configured Supabase '
                                'admin account to load and manage live platform data.',
                      style: TextStyle(color: colors.onSecondaryContainer),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Service configuration',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          _previewTile(
            Icons.location_city_outlined,
            'Service areas and pincodes',
            'Create operating areas, add pincodes and manage boundaries',
            route: '/service-areas',
          ),
          _previewTile(
            Icons.directions_car_outlined,
            'Vehicle categories',
            'Create and enable bike, auto, car and other ride categories',
            route: '/service-areas',
          ),
          _previewTile(
            Icons.currency_rupee_rounded,
            'Fare and commercial rules',
            'Configure base fare, distance/time rates and minimum fare',
            route: '/service-areas',
          ),
          _previewTile(
            Icons.business_center_outlined,
            'Driver business models',
            'Set subscription, commission or hybrid model per pincode',
            route: '/service-areas',
          ),
          const SizedBox(height: 14),
          Text(
            'Platform operations',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          _previewTile(
            Icons.verified_user_outlined,
            'Driver and KYC approvals',
            'Review vehicle details, documents and service-pincode requests',
            route: '/operations',
          ),
          _previewTile(
            Icons.route_outlined,
            'Ride operations',
            'Review active rides, driver assignment and operational status',
            route: '/operations',
          ),
          _previewTile(
            Icons.support_agent_outlined,
            'Customer support',
            'Review ride-linked support requests and resolutions',
            route: '/operations',
          ),
          _previewTile(
            Icons.sos_outlined,
            'Safety and SOS queue',
            'Review driver safety events and emergency escalations',
            route: '/operations',
          ),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Notification centre'),
            subtitle: const Text(
              'Send a test push to Customer, Captain, Admin or selected devices',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/notifications'),
          ),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: () => context.push('/operations'),
            icon: const Icon(Icons.dashboard_outlined),
            label: const Text('Explore operations dashboard'),
          ),
          const SizedBox(height: 8),
          if (signedIn)
            OutlinedButton.icon(
              onPressed: QuickRideAuth.signOut,
              icon: const Icon(Icons.logout),
              label: const Text('Sign out and switch administrator account'),
            )
          else
            FilledButton.icon(
              onPressed: _signInBusy ? null : _signIn,
              icon: _signInBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login),
              label: Text(
                _signInBusy ? 'Signing in…' : 'Sign in to manage Alvzyo',
              ),
            ),
        ],
      ),
      bottomNavigationBar: const AdminBottomNavigationBar(currentIndex: 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!QuickRideBackend.isInitialized || !_hasAdminAccess) {
      return _previewScreen();
    }

    final areas = directory?['service_areas'] as List<dynamic>? ?? [];
    return Scaffold(
      drawer: const AdminNavigationDrawer(),
      appBar: AppBar(
        title: Text(_sections[widget.section] ?? 'Service areas & fares'),
        actions: [
          IconButton(
            onPressed: busy ? null : load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            onPressed: QuickRideAuth.signOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      bottomNavigationBar: const AdminBottomNavigationBar(currentIndex: 2),
      body: RefreshIndicator(
        onRefresh: load,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (errorText != null)
              Text(
                errorText!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (widget.section == null)
              for (final entry in _sections.entries)
                Card(
                  child: ListTile(
                    title: Text(entry.value),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/service-areas/${entry.key}'),
                  ),
                ),
            if (widget.section == 'vehicles') ...[
              SwitchListTile(
                title: const Text('Parcel delivery'),
                subtitle: const Text(
                  'Global availability for configured pincodes',
                ),
                value: directory?['parcel_enabled'] == true,
                onChanged: busy ? null : (value) => _parcel(value),
              ),
              Text(
                'Ride services',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 6),
              const Text(
                'A global switch overrides every pincode. Enabled rides also need a local switch and a published fare. Parcel delivery also requires a flat fare for each eligible vehicle below.',
              ),
              TextField(
                controller: categoryCode,
                textCapitalization: TextCapitalization.none,
                decoration: const InputDecoration(
                  labelText: 'Category code',
                  hintText: 'bike, auto, car',
                  helperText: 'Lowercase letters, numbers and underscores.',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: categoryName,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: busy ? null : createVehicleCategory,
                child: const Text('Create vehicle category'),
              ),
              if (vehicleCategories.isEmpty)
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('No vehicle categories created yet.'),
                  subtitle: Text(
                    'Create the categories your operating area will support.',
                  ),
                )
              else
                ...vehicleCategories.map((category) {
                  final id = (category['id'] as num).toInt();
                  final active = category['is_active'] == true;
                  return SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: active,
                    title: Text(category['name'].toString()),
                    subtitle: Text(
                      category['code'].toString() +
                          (active ? ' · Available for booking' : ' · Disabled'),
                    ),
                    onChanged: busy
                        ? null
                        : (value) => setVehicleCategoryActive(id, value),
                  );
                }),
            ],
            if (widget.section == 'fares') ...[
              DropdownButtonFormField<int>(
                initialValue: selectedPincodeId,
                decoration: const InputDecoration(labelText: 'Pincode'),
                items: _pincodes
                    .map(
                      (pin) => DropdownMenuItem<int>(
                        value: (pin['id'] as num).toInt(),
                        child: Text(pin['pincode'].toString()),
                      ),
                    )
                    .toList(),
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        selectedPincodeId = value;
                        selectedCategoryId = null;
                        _loadSelectedFare();
                      }),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                key: ValueKey(selectedPincodeId),
                initialValue: selectedCategoryId,
                decoration: const InputDecoration(
                  labelText: 'Enabled vehicle category',
                ),
                items: _enabledVehicles(selectedPincodeId).map((item) {
                  return DropdownMenuItem(
                    value: (item['id'] as num).toInt(),
                    child: Text(item['name'].toString()),
                  );
                }).toList(),
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        selectedCategoryId = value;
                        _loadSelectedFare();
                      }),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: baseFare,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Base fare (₹)'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: perKmRate,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Rate per kilometre (₹)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: perMinuteRate,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Rate per minute (₹)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: minimumFare,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Minimum fare (₹)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: bookingFee,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Booking fee (₹)'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: fareMultiplier,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Fare multiplier'),
              ),
              const SizedBox(height: 10),
              FilledButton(
                onPressed:
                    busy ||
                        selectedPincodeId == null ||
                        selectedCategoryId == null
                    ? null
                    : saveFareConfig,
                child: const Text('Preview fare'),
              ),
            ],
            if (widget.section == 'history') ...[
              const SizedBox(height: 12),
              Text(
                'Fare configuration history',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              ...fareConfigs.map((fare) {
                final area =
                    fare['service_areas'] as Map<String, dynamic>? ?? {};
                final category =
                    fare['vehicle_categories'] as Map<String, dynamic>? ?? {};
                final active = _currentFare(fare);
                final pin = fare['service_area_pincodes'] as Map?;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${pin?['pincode'] ?? area['name'] ?? 'Area fallback'} · ${category['name'] ?? 'Vehicle'}',
                  ),
                  subtitle: Text(
                    [
                      for (final field in _fareLabels.entries)
                        '${field.value} ${fare[field.key]}',
                      'Effective ${fare['valid_from']}',
                      active ? 'Active' : 'Historical or scheduled',
                    ].join(' · '),
                  ),
                  trailing: active
                      ? const Icon(Icons.check_circle, color: Colors.green)
                      : const Icon(Icons.history),
                );
              }),
            ],
            if (widget.section == 'areas') ...[
              Text(
                'Create city or operating area',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              TextField(
                controller: areaName,
                decoration: const InputDecoration(labelText: 'Area name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: city,
                decoration: const InputDecoration(labelText: 'City'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: state,
                decoration: const InputDecoration(labelText: 'State'),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: busy ? null : createArea,
                child: const Text('Create area'),
              ),
              if (areas.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text(
                  'Activate service area',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                ...areas.map((item) {
                  final area = Map<String, dynamic>.from(item as Map);
                  final active = area['is_active'] == true;
                  return SwitchListTile(
                    value: active,
                    title: Text(
                      area['name'].toString() + ' · ' + area['city'].toString(),
                    ),
                    subtitle: Text(area['state'].toString()),
                    onChanged: busy
                        ? null
                        : (value) =>
                              activateArea((area['id'] as num).toInt(), value),
                  );
                }),
              ],
            ],
            if (widget.section == 'add') ...[
              DropdownButtonFormField<String>(
                initialValue: selectedAreaId,
                decoration: const InputDecoration(
                  labelText: 'Service area for new pincode',
                ),
                items: areas.map((item) {
                  final area = Map<String, dynamic>.from(item as Map);
                  return DropdownMenuItem(
                    value: area['id'].toString(),
                    child: Text(
                      area['name'].toString() + ' · ' + area['city'].toString(),
                    ),
                  );
                }).toList(),
                onChanged: busy
                    ? null
                    : (value) => setState(() => selectedAreaId = value),
              ),
              const SizedBox(height: 24),
              Text(
                'Pincode commercial configuration',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              TextField(
                controller: pin,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: 'Six-digit Indian pincode',
                  counterText: '',
                ),
              ),
              DropdownButtonFormField<String>(
                initialValue: model,
                decoration: const InputDecoration(labelText: 'Business model'),
                items: const [
                  DropdownMenuItem(
                    value: 'subscription',
                    child: Text('Subscription'),
                  ),
                  DropdownMenuItem(
                    value: 'commission',
                    child: Text('Commission'),
                  ),
                  DropdownMenuItem(value: 'hybrid', child: Text('Hybrid')),
                ],
                onChanged: busy
                    ? null
                    : (value) =>
                          setState(() => model = value ?? 'subscription'),
              ),
              if (model != 'commission') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: subscriptionAmount,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Subscription amount (INR)',
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: period,
                  decoration: const InputDecoration(
                    labelText: 'Subscription billing period',
                  ),
                  items: const [
                    DropdownMenuItem(value: 'day', child: Text('Daily')),
                    DropdownMenuItem(value: 'week', child: Text('Weekly')),
                    DropdownMenuItem(value: 'month', child: Text('Monthly')),
                    DropdownMenuItem(value: 'year', child: Text('Yearly')),
                  ],
                  onChanged: busy
                      ? null
                      : (value) => setState(() => period = value ?? 'day'),
                ),
              ],
              if (model != 'subscription') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: commissionPercent,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Commission percentage',
                  ),
                ),
              ],
              const SizedBox(height: 8),
              const SizedBox(height: 12),
              DropdownButtonFormField<bool>(
                initialValue: _copyFares,
                decoration: const InputDecoration(labelText: 'Fare setup'),
                items: const [
                  DropdownMenuItem(value: false, child: Text('Set new fares')),
                  DropdownMenuItem(
                    value: true,
                    child: Text('Proceed with existing fares'),
                  ),
                ],
                onChanged: busy
                    ? null
                    : (value) => setState(() => _copyFares = value ?? false),
              ),
              if (_copyFares)
                DropdownButtonFormField<int>(
                  initialValue: _sourcePincode,
                  decoration: const InputDecoration(
                    labelText: 'Copy fares from pincode',
                  ),
                  items: _pincodes
                      .where(
                        (pin) => fareConfigs.any(
                          (rule) =>
                              rule['pincode_id'] == pin['id'] &&
                              _currentFare(rule),
                        ),
                      )
                      .map(
                        (pin) => DropdownMenuItem(
                          value: (pin['id'] as num).toInt(),
                          child: Text(pin['pincode'].toString()),
                        ),
                      )
                      .toList(),
                  onChanged: busy
                      ? null
                      : (value) => setState(() => _sourcePincode = value),
                ),
              FilledButton(
                onPressed: busy || areas.isEmpty ? null : savePincode,
                child: const Text('Review vehicle fares'),
              ),
            ],
            if (const {
              'areas',
              'vehicles',
              'dispatch',
            }.contains(widget.section)) ...[
              const SizedBox(height: 20),
              TextField(
                decoration: const InputDecoration(
                  labelText: 'Search pincodes',
                  prefixIcon: Icon(Icons.search),
                ),
                keyboardType: TextInputType.number,
                onChanged: (value) => setState(() => _pinSearch = value.trim()),
              ),
              SwitchListTile(
                title: const Text('Active pincodes only'),
                value: _activePinsOnly,
                onChanged: (value) => setState(() => _activePinsOnly = value),
              ),
              if (directory == null)
                OutlinedButton(
                  onPressed: busy ? null : load,
                  child: const Text('Load service areas'),
                )
              else
                ...areas.map((item) {
                  final area = Map<String, dynamic>.from(item as Map);
                  final pins = _asRows(area['service_area_pincodes'])
                      .where(
                        (pin) =>
                            pin['pincode'].toString().contains(_pinSearch) &&
                            (!_activePinsOnly || pin['is_active'] == true),
                      )
                      .toList();
                  if (pins.isEmpty) return const SizedBox.shrink();
                  return Card(
                    child: ExpansionTile(
                      title: Text(
                        area['name'].toString() +
                            ' · ' +
                            area['city'].toString(),
                      ),
                      initiallyExpanded: _pinSearch.isNotEmpty,
                      children: pins.map((item) {
                        final pincode = Map<String, dynamic>.from(item as Map);
                        final configs = _asRows(
                          pincode['service_area_commercial_configs'],
                        );
                        final activeConfigs = configs
                            .where((c) => c['is_active'] == true)
                            .toList();
                        final modelName = activeConfigs.isEmpty
                            ? 'Not configured'
                            : activeConfigs.last['business_model'].toString();
                        final dispatchRows = _asRows(
                          pincode['service_area_dispatch_configs'],
                        );
                        final dispatch = dispatchRows.isEmpty
                            ? <String, dynamic>{}
                            : Map<String, dynamic>.from(
                                dispatchRows.first as Map,
                              );
                        final radiusLabel = dispatch.isEmpty
                            ? 'Default dispatch settings'
                            : 'Timed expansion · batch ${dispatch['offer_batch_size']}';
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.section == 'areas')
                              SwitchListTile(
                                value: pincode['is_active'] == true,
                                title: Text(
                                  [
                                    pincode['pincode'],
                                    pincode['label'],
                                  ].whereType<String>().join(' · '),
                                ),
                                subtitle: Text(modelName + ' · ' + radiusLabel),
                                onChanged: busy
                                    ? null
                                    : (value) => setPincodeActive(
                                        (pincode['id'] as num).toInt(),
                                        value,
                                      ),
                              ),
                            if (widget.section == 'areas')
                              Wrap(
                                children: [
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => _editPin(pincode, false),
                                    child: const Text('Edit label'),
                                  ),
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => _editPin(pincode, true),
                                    child: const Text('Archive pincode'),
                                  ),
                                ],
                              ),
                            if (widget.section == 'vehicles')
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Vehicle types in this pincode',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleSmall,
                                    ),
                                    const SizedBox(height: 4),
                                    ...vehicleCategories
                                        .where(
                                          (category) =>
                                              category['is_active'] == true,
                                        )
                                        .map((category) {
                                          final categoryId =
                                              (category['id'] as num).toInt();
                                          final mappingRows =
                                              pincode['service_area_pincode_vehicles']
                                                  as List<dynamic>? ??
                                              [];
                                          Map<String, dynamic>? mapping;
                                          for (final row in mappingRows) {
                                            final data =
                                                Map<String, dynamic>.from(
                                                  row as Map,
                                                );
                                            if ((data['vehicle_category_id']
                                                        as num)
                                                    .toInt() ==
                                                categoryId) {
                                              mapping = data;
                                              break;
                                            }
                                          }
                                          final enabled =
                                              mapping?['is_enabled'] == true;
                                          return Column(
                                            children: [
                                              SwitchListTile(
                                                dense: true,
                                                contentPadding: EdgeInsets.zero,
                                                title: Text(
                                                  category['name'].toString(),
                                                ),
                                                subtitle: Text(
                                                  enabled
                                                      ? 'Shown to customers'
                                                      : 'Hidden from customers',
                                                ),
                                                value: enabled,
                                                onChanged: busy
                                                    ? null
                                                    : (value) =>
                                                          setPincodeVehicleEnabled(
                                                            (pincode['id']
                                                                    as num)
                                                                .toInt(),
                                                            categoryId,
                                                            value,
                                                          ),
                                              ),
                                              if (enabled && mapping != null)
                                                SwitchListTile(
                                                  dense: true,
                                                  title: Text(
                                                    "Parcel · ${category['name']}",
                                                  ),
                                                  subtitle:
                                                      mapping['parcel_enabled'] ==
                                                          true
                                                      ? TextButton(
                                                          onPressed: busy
                                                              ? null
                                                              : () => _parcel(
                                                                  true,
                                                                  mapping,
                                                                ),
                                                          child: Text(
                                                            "Edit flat fare · ₹${mapping['parcel_fare']}",
                                                          ),
                                                        )
                                                      : null,
                                                  value:
                                                      mapping['parcel_enabled'] ==
                                                      true,
                                                  onChanged: busy
                                                      ? null
                                                      : (v) =>
                                                            _parcel(v, mapping),
                                                ),
                                            ],
                                          );
                                        }),
                                  ],
                                ),
                              ),
                            if (widget.section == 'dispatch')
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    left: 16,
                                    bottom: 8,
                                  ),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      TextButton.icon(
                                        onPressed: busy
                                            ? null
                                            : () => _editCommercial(pincode),
                                        icon: const Icon(
                                          Icons.price_change_outlined,
                                        ),
                                        label: Text(
                                          'Commercial model · $modelName',
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: busy
                                            ? null
                                            : () =>
                                                  _editDispatchConfig(pincode),
                                        icon: const Icon(Icons.tune, size: 18),
                                        label: const Text('Configure dispatch'),
                                      ),
                                      TextButton.icon(
                                        onPressed: busy
                                            ? null
                                            : () =>
                                                  _configureSharedAuto(pincode),
                                        icon: const Icon(
                                          Icons.groups_2_outlined,
                                          size: 18,
                                        ),
                                        label: const Text(
                                          'Shared Auto settings',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        );
                      }).toList(),
                    ),
                  );
                }),
            ],
          ],
        ),
      ),
    );
  }
}
