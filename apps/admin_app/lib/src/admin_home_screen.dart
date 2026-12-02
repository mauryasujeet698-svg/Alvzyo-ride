import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'admin_navigation_drawer.dart';
import 'admin_bottom_navigation.dart';
import 'admin_access.dart';

class AdminHomeScreen extends StatefulWidget {
  const AdminHomeScreen({super.key});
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
  final boundaryJson = TextEditingController();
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
    boundaryJson.dispose();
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
      if (mounted) setState(() => errorText = 'Admin authorization could not be checked. Check your connection and retry.');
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
        const SnackBar(content: Text('Alvzyo sign-in service is not initialized. Check the connection and app configuration.')),
      );
      return;
    }
    setState(() => _signInBusy = true);
    try {
      await AdminAccess.signIn();
    } catch (error) {
      if (mounted) {
        final details = error.toString();
        final safeDetails = details.length > 180 ? details.substring(0, 180) : details;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Google sign-in failed: $safeDetails')),
        );
      }
    } finally {
      if (mounted) setState(() => _signInBusy = false);
    }
  }

  Future<Map<String, dynamic>> call(String action, [Map<String, dynamic> extra = const {}]) async {
    final result = await QuickRideBackend.invoke(
      'admin-service-areas',
      body: {'action': action, ...extra},
    );
    return Map<String, dynamic>.from(result.data as Map);
  }

  Future<void> run(Future<void> Function() task) async {
    setState(() { busy = true; errorText = null; });
    try {
      await task();
    } catch (error) {
      if (mounted) {
        final details = error.toString().replaceFirst('FunctionException', '').trim();
        errorText = 'Admin request failed: ${details.length > 160 ? details.substring(0, 160) : details}';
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
      vehicleCategories = (results[1]!['vehicle_categories'] as List<dynamic>? ?? [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    }
    if (results[2] != null) {
      fareConfigs = (results[2]!['fare_configs'] as List<dynamic>? ?? [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    }
    if (failed.isNotEmpty) {
      errorText = 'Some area settings could not load: ${failed.join(', ')}. The available sections are still usable.';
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
        : (selectedAreaRows.first['service_area_pincodes'] as List<dynamic>? ?? []);
    final selectedPincodeStillExists = pincodeRows.any(
      (item) => (item['id'] as num).toInt() == selectedPincodeId,
    );
    if (!selectedPincodeStillExists) {
      selectedPincodeId = pincodeRows.isEmpty
          ? null
          : (pincodeRows.first['id'] as num).toInt();
    }
    final activeCategories = vehicleCategories.where((item) => item['is_active'] == true);
    if (selectedCategoryId == null || !activeCategories.any((item) => item['id'] == selectedCategoryId)) {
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
      'initial_radius_m': 'Initial driver search radius (metres)',
      'max_radius_m': 'Maximum driver search radius (metres)',
      'radius_step_m': 'Search expansion step (metres)',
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
                children: fields.entries.map((entry) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: TextField(
                      controller: entry.value,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: labels[entry.key]),
                    ),
                  );
                }).toList(),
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
        throw StateError('One or more dispatch settings are outside the permitted range. Check the values and try again.');
      }

      await run(() async {
        await call('set_dispatch_config', {
          'pincodeId': (pincode['id'] as num).toInt(),
          ...values,
        });
        await loadWithoutBusy();
      });
    } catch (error) {
      if (mounted) setState(() => errorText = 'Admin request failed. Please try again.');
    } finally {
      for (final controller in fields.values) {
        controller.dispose();
      }
    }
  }

  Future<void> saveFareConfig() async {
    await run(() async {
      if (selectedAreaId == null || selectedCategoryId == null) {
        throw StateError('Select a service area and an active vehicle category.');
      }
      await call('create_fare_config', {
        'serviceAreaId': int.parse(selectedAreaId!),
        if (selectedPincodeId != null) 'pincodeId': selectedPincodeId,
        'vehicleCategoryId': selectedCategoryId,
        'baseFare': _fareValue(baseFare, 'base fare'),
        'perKmRate': _fareValue(perKmRate, 'per-kilometre rate'),
        'perMinuteRate': _fareValue(perMinuteRate, 'per-minute rate'),
        'minimumFare': _fareValue(minimumFare, 'minimum fare'),
        'bookingFee': _fareValue(bookingFee, 'booking fee'),
        'multiplier': _fareValue(fareMultiplier, 'fare multiplier'),
      });
      await loadWithoutBusy();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('New fare rule published. Previous fare history is retained.')),
        );
      }
    });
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
      await call('set_service_area_active', {'serviceAreaId': id, 'isActive': active});
      await loadWithoutBusy();
    });
  }

  Future<void> savePincode() async {
    await run(() async {
      if (selectedAreaId == null) throw StateError('Create or select a service area.');
      final created = await call('create_pincode', {
        'serviceAreaId': int.parse(selectedAreaId!),
        'pincode': pin.text.trim(),
      });
      final pincode = Map<String, dynamic>.from(created['pincode'] as Map);
      final pincodeId = (pincode['id'] as num).toInt();
      final config = <String, dynamic>{
        'pincodeId': pincodeId,
        'businessModel': model,
      };
      if (model == 'subscription' || model == 'hybrid') {
        config['subscriptionAmount'] = double.parse(subscriptionAmount.text.trim());
        config['subscriptionPeriod'] = period;
      }
      if (model == 'commission' || model == 'hybrid') {
        config['commissionPercent'] = double.parse(commissionPercent.text.trim());
      }
      await call('configure_commercial', config);

      final rawBoundary = boundaryJson.text.trim();
      if (rawBoundary.isNotEmpty) {
        await call('set_pincode_boundary', {
          'pincodeId': pincodeId,
          'geojson': jsonDecode(rawBoundary),
        });
      }
      await loadWithoutBusy();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(
            rawBoundary.isEmpty
                ? 'Pincode and model saved. Add a GeoJSON boundary before activation.'
                : 'Pincode and model saved. Activate the parent service area, then the pincode.',
          )),
        );
      }
    });
  }

  Future<void> _configureSharedAuto(Map<String, dynamic> pincode) async {
    final configRows = _asRows(pincode['shared_auto_configs']);
    final current = configRows.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(configRows.first as Map);
    final seatCapacity = TextEditingController(text: (current['seat_capacity'] ?? 3).toString());
    final maxDetour = TextEditingController(text: (current['max_detour_percent'] ?? 40).toString());
    final maxExtraMinutes = TextEditingController(text: (current['max_extra_minutes'] ?? 15).toString());
    final fareSharePercent = TextEditingController(text: (current['fare_share_percent_per_seat'] ?? 35).toString());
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
                      subtitle: const Text('Auto only. Private rides remain available independently.'),
                      onChanged: (value) => setDialogState(() => enabled = value),
                    ),
                    TextField(
                      controller: seatCapacity,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Maximum passengers per Auto',
                        helperText: 'Hard maximum: 3 passengers across all bookings.',
                      ),
                    ),
                    TextField(
                      controller: maxDetour,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Maximum passenger route detour (%)'),
                    ),
                    TextField(
                      controller: maxExtraMinutes,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Maximum extra travel time (minutes)'),
                    ),
                    TextField(
                      controller: fareSharePercent,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Fare share per passenger (%)',
                        helperText: 'Applied to the private fare estimate for each booking.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Save settings')),
            ],
          ),
        ),
      );
      if (save != true) return;
      final capacity = int.tryParse(seatCapacity.text.trim());
      final detour = double.tryParse(maxDetour.text.trim());
      final extra = int.tryParse(maxExtraMinutes.text.trim());
      final fareShare = double.tryParse(fareSharePercent.text.trim());
      if (capacity == null || detour == null || extra == null || fareShare == null) {
        throw StateError('Enter valid numeric values for every Shared Auto setting.');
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
  }) =>
      Card(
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
            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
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
                  Icon(Icons.visibility_outlined,
                      color: colors.onSecondaryContainer),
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
          Text('Service configuration',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          _previewTile(
            Icons.location_city_outlined,
            'Service areas and pincodes',
            'Create operating areas, add pincodes and manage boundaries', route: '/service-areas'
          ),
          _previewTile(
            Icons.directions_car_outlined,
            'Vehicle categories',
            'Create and enable bike, auto, car and other ride categories', route: '/service-areas'
          ),
          _previewTile(
            Icons.currency_rupee_rounded,
            'Fare and commercial rules',
            'Configure base fare, distance/time rates and minimum fare', route: '/service-areas'
          ),
          _previewTile(
            Icons.business_center_outlined,
            'Driver business models',
            'Set subscription, commission or hybrid model per pincode', route: '/service-areas'
          ),
          const SizedBox(height: 14),
          Text('Platform operations',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          _previewTile(
            Icons.verified_user_outlined,
            'Driver and KYC approvals',
            'Review vehicle details, documents and service-pincode requests', route: '/operations'
          ),
          _previewTile(
            Icons.route_outlined,
            'Ride operations',
            'Review active rides, driver assignment and operational status', route: '/operations'
          ),
          _previewTile(
            Icons.support_agent_outlined,
            'Customer support',
            'Review ride-linked support requests and resolutions', route: '/operations'
          ),
          _previewTile(
            Icons.sos_outlined,
            'Safety and SOS queue',
            'Review driver safety events and emergency escalations', route: '/operations'
          ),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Notification centre'),
            subtitle: const Text('Send a test push to Customer, Captain, Admin or selected devices'),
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
              icon: _signInBusy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login),
              label: Text(_signInBusy ? 'Signing in…' : 'Sign in to manage Alvzyo'),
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
        title: const Text('Service areas & fares'),
        actions: [
          IconButton(onPressed: busy ? null : load, icon: const Icon(Icons.refresh)),
          IconButton(onPressed: QuickRideAuth.signOut, icon: const Icon(Icons.logout)),
        ],
      ),
      bottomNavigationBar: const AdminBottomNavigationBar(currentIndex: 2),
      body: RefreshIndicator(
        onRefresh: load,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Service-area management', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Set up a service area, add pincodes and configure a commercial model independently for each pincode.'),
            if (errorText != null) ...[
              const SizedBox(height: 12),
              Text(errorText!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 20),
            Text('Vehicle categories', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 6),
            const Text('Create the vehicle types offered on Alvzyo. Enable a category only when it is ready for bookings.'),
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
                subtitle: Text('Create the categories your operating area will support.'),
              )
            else
              ...vehicleCategories.map((category) {
                final id = (category['id'] as num).toInt();
                final active = category['is_active'] == true;
                return SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: active,
                  title: Text(category['name'].toString()),
                  subtitle: Text(category['code'].toString() + (active ? ' · Available for booking' : ' · Disabled')),
                  onChanged: busy ? null : (value) => setVehicleCategoryActive(id, value),
                );
              }),
            const Divider(height: 32),
            Text('Fare rules by service area and vehicle', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 6),
            const Text('Publish a new effective-dated fare rule. Existing rides keep the fare snapshot they were quoted.'),
            DropdownButtonFormField<String>(
              initialValue: selectedAreaId,
              decoration: const InputDecoration(labelText: 'Service area'),
              items: areas.map((item) {
                final area = Map<String, dynamic>.from(item as Map);
                return DropdownMenuItem(
                  value: area['id'].toString(),
                  child: Text(area['name'].toString() + ' · ' + area['city'].toString()),
                );
              }).toList(),
              onChanged: busy ? null : (value) => setState(() {
                selectedAreaId = value;
                selectedPincodeId = null;
              }),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              initialValue: selectedPincodeId,
              decoration: const InputDecoration(
                labelText: 'Pincode (recommended)',
                helperText: 'A pincode-specific fare takes priority over the area fallback.',
              ),
              items: areas
                  .where((item) => item['id'].toString() == selectedAreaId)
                  .expand((item) => (item['service_area_pincodes'] as List<dynamic>? ?? []))
                  .map((item) {
                final pincode = Map<String, dynamic>.from(item as Map);
                return DropdownMenuItem<int>(
                  value: (pincode['id'] as num).toInt(),
                  child: Text(pincode['pincode'].toString() +
                      (pincode['is_active'] == true ? ' · Active' : ' · Inactive')),
                );
              }).toList(),
              onChanged: busy ? null : (value) => setState(() => selectedPincodeId = value),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              initialValue: selectedCategoryId,
              decoration: const InputDecoration(labelText: 'Active vehicle category'),
              items: vehicleCategories.where((item) => item['is_active'] == true).map((item) {
                return DropdownMenuItem(
                  value: (item['id'] as num).toInt(),
                  child: Text(item['name'].toString()),
                );
              }).toList(),
              onChanged: busy ? null : (value) => setState(() => selectedCategoryId = value),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: baseFare,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Base fare (₹)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: perKmRate,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Rate per kilometre (₹)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: perMinuteRate,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Rate per minute (₹)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: minimumFare,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Minimum fare (₹)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: bookingFee,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Booking fee (₹)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: fareMultiplier,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Fare multiplier'),
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: busy || areas.isEmpty || selectedCategoryId == null ? null : saveFareConfig,
              child: const Text('Publish fare rule'),
            ),
            if (fareConfigs.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Fare configuration history', style: Theme.of(context).textTheme.titleMedium),
              ...fareConfigs.map((fare) {
                final area = fare['service_areas'] as Map<String, dynamic>? ?? {};
                final category = fare['vehicle_categories'] as Map<String, dynamic>? ?? {};
                final active = fare['is_active'] == true;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text((area['city']?.toString() ?? area['name']?.toString() ?? 'Area') + ' · ' + (category['name']?.toString() ?? 'Vehicle')),
                  subtitle: Text(
                    'Base ₹' + (fare['base_fare'] as num).toStringAsFixed(0) +
                    ' · ₹' + (fare['per_km_rate'] as num).toStringAsFixed(0) + '/km' +
                    ' · ' + (active ? 'Active' : 'Historical'),
                  ),
                  trailing: active ? const Icon(Icons.check_circle, color: Colors.green) : const Icon(Icons.history),
                );
              }),
            ],
            const Divider(height: 32),
            Text('Create city or operating area', style: Theme.of(context).textTheme.titleLarge),
            TextField(controller: areaName, decoration: const InputDecoration(labelText: 'Area name')),
            const SizedBox(height: 8),
            TextField(controller: city, decoration: const InputDecoration(labelText: 'City')),
            const SizedBox(height: 8),
            TextField(controller: state, decoration: const InputDecoration(labelText: 'State')),
            const SizedBox(height: 8),
            FilledButton(onPressed: busy ? null : createArea, child: const Text('Create area')),
            if (areas.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text('Activate service area', style: Theme.of(context).textTheme.titleLarge),
              ...areas.map((item) {
                final area = Map<String, dynamic>.from(item as Map);
                final active = area['is_active'] == true;
                return SwitchListTile(
                  value: active,
                  title: Text(area['name'].toString() + ' · ' + area['city'].toString()),
                  subtitle: Text(area['state'].toString()),
                  onChanged: busy ? null : (value) => activateArea((area['id'] as num).toInt(), value),
                );
              }),
              DropdownButtonFormField<String>(
                initialValue: selectedAreaId,
                decoration: const InputDecoration(labelText: 'Service area for new pincode'),
                items: areas.map((item) {
                  final area = Map<String, dynamic>.from(item as Map);
                  return DropdownMenuItem(
                    value: area['id'].toString(),
                    child: Text(area['name'].toString() + ' · ' + area['city'].toString()),
                  );
                }).toList(),
                onChanged: busy ? null : (value) => setState(() => selectedAreaId = value),
              ),
            ],
            const SizedBox(height: 24),
            Text('Pincode commercial configuration', style: Theme.of(context).textTheme.titleLarge),
            TextField(
              controller: pin,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Six-digit Indian pincode', counterText: ''),
            ),
            DropdownButtonFormField<String>(
              initialValue: model,
              decoration: const InputDecoration(labelText: 'Business model'),
              items: const [
                DropdownMenuItem(value: 'subscription', child: Text('Subscription')),
                DropdownMenuItem(value: 'commission', child: Text('Commission')),
                DropdownMenuItem(value: 'hybrid', child: Text('Hybrid')),
              ],
              onChanged: busy ? null : (value) => setState(() => model = value ?? 'subscription'),
            ),
            if (model != 'commission') ...[
              const SizedBox(height: 8),
              TextField(
                controller: subscriptionAmount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Subscription amount (INR)'),
              ),
              DropdownButtonFormField<String>(
                initialValue: period,
                decoration: const InputDecoration(labelText: 'Subscription billing period'),
                items: const [
                  DropdownMenuItem(value: 'day', child: Text('Daily')),
                  DropdownMenuItem(value: 'week', child: Text('Weekly')),
                  DropdownMenuItem(value: 'month', child: Text('Monthly')),
                  DropdownMenuItem(value: 'year', child: Text('Yearly')),
                ],
                onChanged: busy ? null : (value) => setState(() => period = value ?? 'day'),
              ),
            ],
            if (model != 'subscription') ...[
              const SizedBox(height: 8),
              TextField(
                controller: commissionPercent,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Commission percentage'),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: boundaryJson,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Verified GeoJSON Polygon or MultiPolygon boundary',
                helperText: 'Required to activate booking service in this pincode.',
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy || areas.isEmpty ? null : savePincode,
              child: const Text('Save pincode and model'),
            ),
            const SizedBox(height: 20),
            Text('Configured pincodes', style: Theme.of(context).textTheme.titleLarge),
            if (directory == null)
              OutlinedButton(onPressed: busy ? null : load, child: const Text('Load service areas'))
            else
              ...areas.map((item) {
                final area = Map<String, dynamic>.from(item as Map);
                final pins = area['service_area_pincodes'] as List<dynamic>? ?? [];
                return Card(
                  child: ExpansionTile(
                    title: Text(area['name'].toString() + ' · ' + area['city'].toString()),
                    children: pins.map((item) {
                      final pincode = Map<String, dynamic>.from(item as Map);
                      final configs = _asRows(pincode['service_area_commercial_configs']);
                      final activeConfigs = configs.where((c) => c['is_active'] == true).toList();
                      final modelName = activeConfigs.isEmpty
                          ? 'Not configured'
                          : activeConfigs.last['business_model'].toString();
                      final dispatchRows = _asRows(pincode['service_area_dispatch_configs']);
                      final dispatch = dispatchRows.isEmpty
                          ? <String, dynamic>{}
                          : Map<String, dynamic>.from(dispatchRows.first as Map);
                      final radiusLabel = dispatch.isEmpty
                          ? 'Default dispatch settings'
                          : '${dispatch['initial_radius_m']} m → ${dispatch['max_radius_m']} m · batch ${dispatch['offer_batch_size']}';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SwitchListTile(
                            value: pincode['is_active'] == true,
                            title: Text(pincode['pincode'].toString()),
                            subtitle: Text(modelName + ' · ' + radiusLabel),
                            onChanged: busy ? null : (value) => setPincodeActive((pincode['id'] as num).toInt(), value),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Vehicle types in this pincode',
                                    style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 4),
                                ...vehicleCategories
                                    .where((category) => category['is_active'] == true)
                                    .map((category) {
                                  final categoryId = (category['id'] as num).toInt();
                                  final mappingRows = pincode['service_area_pincode_vehicles'] as List<dynamic>? ?? [];
                                  Map<String, dynamic>? mapping;
                                  for (final row in mappingRows) {
                                    final data = Map<String, dynamic>.from(row as Map);
                                    if ((data['vehicle_category_id'] as num).toInt() == categoryId) {
                                      mapping = data;
                                      break;
                                    }
                                  }
                                  final enabled = mapping?['is_enabled'] == true;
                                  return SwitchListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(category['name'].toString()),
                                    subtitle: Text(enabled ? 'Shown to customers' : 'Hidden from customers'),
                                    value: enabled,
                                    onChanged: busy
                                        ? null
                                        : (value) => setPincodeVehicleEnabled(
                                              (pincode['id'] as num).toInt(),
                                              categoryId,
                                              value,
                                            ),
                                  );
                                }),
                              ],
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 16, bottom: 8),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  TextButton.icon(
                                    onPressed: busy ? null : () => _editDispatchConfig(pincode),
                                    icon: const Icon(Icons.tune, size: 18),
                                    label: const Text('Configure dispatch'),
                                  ),
                                  TextButton.icon(
                                    onPressed: busy ? null : () => _configureSharedAuto(pincode),
                                    icon: const Icon(Icons.groups_2_outlined, size: 18),
                                    label: const Text('Shared Auto settings'),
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
        ),
      ),
    );
  }
}
