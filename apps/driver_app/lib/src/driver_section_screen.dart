import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'driver_bottom_navigation.dart';
import 'driver_theme.dart';

class DriverSectionScreen extends StatefulWidget {
  const DriverSectionScreen({super.key, required this.section});
  final String section;

  @override
  State<DriverSectionScreen> createState() => _DriverSectionScreenState();
}

class _DriverSectionScreenState extends State<DriverSectionScreen> {
  late Future<dynamic> _data;
  late final AppLifecycleListener _lifecycleListener;
  bool _signInBusy = false;
  ThemeMode _themeMode = DriverThemeController.mode.value;
  bool _notificationsBusy = false;
  bool _deletingAccount = false;
  String _notificationStatus = 'Not checked';
  String _locationStatus = 'Not checked';
  final _supportSubject = TextEditingController();
  final _supportDescription = TextEditingController();
  bool _supportSubmitting = false;
  String? _supportMessage;

  static const _copy = <String, ({String title, String intro, List<String> details})>{
    'rides': (
      title: 'My rides',
      intro: 'Review your recent and active driver trips.',
      details: ['Active trips', 'Completed trips', 'Ride status and fare history'],
    ),
    'earnings': (
      title: 'Earnings',
      intro: 'Review completed-trip earnings and settlement information.',
      details: ['Completed ride earnings', 'Payment and settlement records', 'Recent earnings summary'],
    ),
    'documents': (
      title: 'Documents',
      intro: 'Manage the verification documents required before going online.',
      details: ['Driving licence', 'Vehicle registration certificate', 'Vehicle insurance'],
    ),
    'profile': (
      title: 'Driver profile',
      intro: 'Your driver and vehicle details are used for verification and ride operations.',
      details: ['Driver verification status', 'Registered vehicle details', 'Approved service area'],
    ),
    'settings': (
      title: 'Settings',
      intro: 'Manage the preferences used by Alvzyo Driver.',
      details: ['Notification and sound preferences', 'Location permission and GPS', 'Account security and sign-out'],
    ),
    'support': (
      title: 'Help & support',
      intro: 'Guidance for using Alvzyo Driver.',
      details: [
        'Before going online, confirm GPS, mobile data and ride notifications are enabled.',
        'For document or account issues, contact Alvzyo operations with your registered phone number and application status.',
        'During an active trip, use the in-app safety control if you need help. For immediate danger in India, call 112 directly.',
        'Never share a customer’s phone number, pickup address, trip details or identity documents outside the trip.',
        'Only enter the customer pickup PIN when you are physically at the pickup point and the customer is present.',
      ],
    ),
    'privacy': (
      title: 'Privacy policy',
      intro: 'Alvzyo processes driver information to provide and protect driver services.',
      details: [
        'Account and vehicle details are used for driver onboarding and identity verification.',
        'Location is shared while online and during active trips to support dispatch, navigation and customer tracking.',
        'Driver documents are stored for verification and reviewed by authorized operations staff.',
        'Ride, fare and settlement records are used for trip history and operational accounting.',
        'Push notification tokens are used for ride offers and account alerts.',
        'Map services process location and route requests to provide maps and directions.',
        'Access to driver records is controlled by authenticated account roles and database policies.',
      ],
    ),
    'terms': (
      title: 'Terms and conditions',
      intro: 'These terms describe the basic conditions for using Alvzyo Driver.',
      details: [
        '1. Account ownership and permitted use: The Alvzyo Driver app may only be used by the person whose identity and driver account have been verified. You must not lend, rent, transfer or share your account with another person. Every ride accepted through your account is your responsibility.',
        '2. Accurate documents and profile: Keep your name, contact details, driving licence, vehicle registration certificate, insurance, permits and vehicle information accurate and up to date. Inform Alvzyo when a document expires, is suspended or changes. False, altered or expired documents may result in suspension.',
        '3. Customer privacy: We share only the information necessary to complete a ride, such as your relevant driver and vehicle details and the pickup or trip information needed by the customer. You must keep customer names, phone numbers, addresses, live locations and trip details confidential and must not copy, sell, publish or use them outside the ride.',
        '4. Availability and location: Go online only when you are ready to accept rides, legally permitted and fit to drive. Keep location permission and a reliable network enabled while online and during an active trip. Alvzyo may use your location for service-area checks, dispatch, navigation, safety and customer tracking.',
        '5. Safe and lawful driving: Follow all applicable traffic rules, speed limits and local laws. Keep the vehicle clean, safe and roadworthy, and carry the documents required by law. Never drive under the influence of alcohol, drugs or any substance that affects safe driving.',
        '6. Ride requests and customer information: Review the pickup, destination, vehicle type and fare information before accepting a request. Do not ask customers to pay an undisclosed amount or move a booking outside the app. Use customer information only to fulfil the assigned ride.',
        'Confirm the pickup PIN only after reaching the pickup point and meeting the customer. Never start a trip without successful verification.',
        'Review the pickup, destination and displayed fare before accepting. Do not request an off-app fare or payment that conflicts with the displayed trip terms.',
        'Cancel only when necessary and select an accurate reason so the customer receives a clear status update.',
        'Use SOS/safety controls during an active ride. The app does not replace emergency services; call 112 directly when immediate help is required.',
        'Fares, commissions, subscriptions and settlements follow the active commercial terms configured for your service area.',
        'Alvzyo may restrict access when verification, safety, legal or account-security requirements are not met.',
      ],
    ),
    'about': (
      title: 'About Alvzyo Driver',
      intro: 'Alvzyo Driver helps approved driver partners receive, manage and complete customer trips.',
      details: [
        'Receive ride offers, review trip details and manage assigned rides.',
        'Navigate to pickup and destination, verify the customer pickup PIN, and update trip status.',
        'View completed-trip history and earnings information when records are available.',
        'Keep GPS, network access and notifications available while online.',
      ],
    ),
  };

  @override
  void initState() {
    super.initState();
    _data = _load();
    DriverThemeController.mode.addListener(_syncThemeMode);
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (widget.section == 'settings') _refreshPermissionStatus();
      },
    );
    if (widget.section == 'settings') _refreshPermissionStatus();
  }

  void _syncThemeMode() {
    if (mounted) setState(() => _themeMode = DriverThemeController.mode.value);
  }

  @override
  void didUpdateWidget(covariant DriverSectionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section != widget.section) {
      _data = _load();
      if (widget.section == 'settings') _refreshPermissionStatus();
    }
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    DriverThemeController.mode.removeListener(_syncThemeMode);
    _supportSubject.dispose();
    _supportDescription.dispose();
    super.dispose();
  }

  Future<void> _refreshPermissionStatus() async {
    try {
      final status = await QuickRideNotifications.getPermissionStatus();
      if (mounted && !_notificationsBusy) {
        setState(() => _notificationStatus = _formatNotificationStatus(status));
      }
    } catch (_) {
      if (mounted && !_notificationsBusy) {
        setState(() => _notificationStatus = 'Unavailable');
      }
    }

    try {
      final permission = await Geolocator.checkPermission();
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (mounted) {
        setState(() => _locationStatus = enabled ? permission.name : 'GPS disabled');
      }
    } catch (_) {
      if (mounted) setState(() => _locationStatus = 'Unavailable');
    }
  }

  String _formatNotificationStatus(String? status) => switch (status) {
    'authorized' => 'Allowed on this device',
    'provisional' => 'Delivered quietly on this device',
    'denied' => 'Off. Allow notifications in device app settings.',
    'notDetermined' => 'Permission has not been requested',
    _ => 'Unavailable',
  };

  Future<void> _enableNotifications() async {
    if (_notificationsBusy) return;
    setState(() => _notificationsBusy = true);
    try {
      final status = await QuickRideNotifications.requestPermission();
      if (mounted) {
        setState(() => _notificationStatus = _formatNotificationStatus(status));
      }
    } catch (_) {
      if (mounted) setState(() => _notificationStatus = 'Permission request failed');
    } finally {
      if (mounted) setState(() => _notificationsBusy = false);
    }
  }

  Future<void> _openAppSettings() async {
    await Geolocator.openAppSettings();
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete your Alvzyo account?'),
        content: const Text('This permanently blocks sign-in. If your account has ride, payment, safety or support history, those records are retained where required and your personal profile is anonymized. This action cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Delete account')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingAccount = true);
    try {
      await QuickRideBackend.invoke('delete-account', body: const {});
      await QuickRideAuth.signOut();
      if (mounted) context.go('/');
    } catch (error) {
      if (mounted) {
        final details = error.toString().replaceFirst('Exception: ', '');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Account deletion could not be completed: ${details.length > 150 ? details.substring(0, 150) : details}')));
      }
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  Future<void> _submitDriverSupport() async {
    final user = QuickRideAuth.currentUser;
    if (user == null) {
      setState(() => _supportMessage = 'Sign in before submitting a support request.');
      return;
    }
    if (_supportSubject.text.trim().isEmpty ||
        _supportDescription.text.trim().isEmpty) {
      setState(() => _supportMessage = 'Enter a subject and describe the issue.');
      return;
    }
    setState(() {
      _supportSubmitting = true;
      _supportMessage = null;
    });
    try {
      await QuickRideBackend.client.from('ride_support_tickets').insert({
        'submitted_by': user.id,
        'category': 'driver',
        'subject': _supportSubject.text.trim(),
        'description': _supportDescription.text.trim(),
        'priority': 'normal',
      });
      if (!mounted) return;
      _supportSubject.clear();
      _supportDescription.clear();
      setState(() {
        _supportMessage = 'Your support request has been submitted.';
        _data = _load();
      });
    } catch (error) {
      if (mounted) setState(() => _supportMessage = 'Could not submit your support request. Please try again.');
    } finally {
      if (mounted) setState(() => _supportSubmitting = false);
    }
  }

  Future<void> _signIn() async {
    if (!QuickRideBackend.isInitialized || _signInBusy) return;
    setState(() => _signInBusy = true);
    try {
      await QuickRideAuth.signInWithGoogle(
        redirectTo: 'com.alvzyo.ride.driver://login-callback',
      );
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

  Future<dynamic> _load() async {
    if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null) {
      return null;
    }
    final user = QuickRideAuth.currentUser!;
    switch (widget.section) {
      case 'rides':
        return QuickRideBackend.client
            .from('rides')
            .select('id,status,estimated_fare,final_fare,created_at')
            .eq('driver_id', user.id)
            .order('created_at', ascending: false)
            .limit(50);
      case 'profile':
        dynamic profileRow;
        dynamic driverRow;
        String? profileLoadIssue;
        String? driverLoadIssue;
        try {
          profileRow = await QuickRideBackend.client.from('profiles')
              .select('full_name,phone_e164,account_status').eq('id', user.id).maybeSingle();
        } catch (error) {
          profileLoadIssue = error.toString();
        }
        try {
          driverRow = await QuickRideBackend.client.from('driver_profiles')
              .select('verification_status,vehicle_make,vehicle_model,vehicle_registration,vehicle_color,active_pincode_id')
              .eq('user_id', user.id).maybeSingle();
        } catch (error) {
          driverLoadIssue = error.toString();
        }
        return {
          'profile': profileRow,
          'driver': driverRow,
          'profile_load_issue': profileLoadIssue,
          'driver_load_issue': driverLoadIssue,
        };
      case 'documents':
        final response = await QuickRideBackend.invoke(
          'driver-ride-actions',
          body: const {'action': 'list_documents'},
        );
        return response.data;
      case 'earnings':
        final response = await QuickRideBackend.invoke(
          'driver-ride-actions',
          body: const {'action': 'get_earnings'},
        );
        return response.data;
      case 'support':
        return QuickRideBackend.client
            .from('ride_support_tickets')
            .select('id,category,subject,status,priority,admin_response,created_at,admin_responded_at')
            .eq('submitted_by', user.id)
            .order('created_at', ascending: false)
            .limit(20);
      default:
        return null;
    }
  }

  String _money(dynamic value) {
    final number = value is num ? value.toDouble() : double.tryParse(value?.toString() ?? '');
    return number == null ? '—' : '₹' + number.toStringAsFixed(2);
  }

  Widget _liveContent(dynamic value) {
    switch (widget.section) {
      case 'rides':
        final rows = value is List ? value : const [];
        if (rows.isEmpty) return const Text('No rides found for this account yet.');
        return Column(
          children: rows.map((raw) {
            final row = Map<String, dynamic>.from(raw as Map);
            final id = row['id'].toString();
            return Card(
              child: ListTile(
                leading: const Icon(Icons.route_outlined),
                title: Text('Ride ' + id.substring(0, id.length < 8 ? id.length : 8)),
                subtitle: Text(row['status'].toString().replaceAll('_', ' ')),
                trailing: Text(_money(row['final_fare'] ?? row['estimated_fare'])),
              ),
            );
          }).toList(),
        );
      case 'profile':
        if (value is! Map) return const Text('Driver profile has not been created yet.');
        final profile = Map<String, dynamic>.from(value['profile'] as Map? ?? const {});
        final row = Map<String, dynamic>.from(value['driver'] as Map? ?? const {});
        final user = QuickRideAuth.currentUser;
        final profileIssue = value['profile_load_issue']?.toString();
        final driverIssue = value['driver_load_issue']?.toString();
        final displayName = (profile['full_name'] ?? user?.userMetadata?['full_name'] ?? 'Driver partner').toString();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(radius: 27, child: Text(displayName.trim().isEmpty ? 'D' : displayName.trim()[0].toUpperCase())),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(displayName, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text(user?.email ?? 'Email unavailable'),
                          Text('Account · ${(profile['account_status'] ?? 'Active').toString()}', style: Theme.of(context).textTheme.bodySmall),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (profileIssue != null || driverIssue != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => setState(() => _data = _load()),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh profile details'),
                ),
              ),
            const SizedBox(height: 10),
            Card(
              child: Column(
                children: [
                  ListTile(leading: const Icon(Icons.phone_outlined), title: const Text('Phone'), subtitle: Text((profile['phone_e164'] ?? 'Not provided').toString())),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.verified_user_outlined), title: const Text('Driver verification'), subtitle: Text((row['verification_status'] ?? 'Not submitted').toString().replaceAll('_', ' '))),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.directions_car_outlined), title: const Text('Vehicle'), subtitle: Text([row['vehicle_make'], row['vehicle_model']].where((v) => v != null && v.toString().trim().isNotEmpty).join(' ').trim().isEmpty ? 'Not provided' : [row['vehicle_make'], row['vehicle_model']].where((v) => v != null && v.toString().trim().isNotEmpty).join(' '))),
                  ListTile(leading: const Icon(Icons.confirmation_number_outlined), title: const Text('Registration'), subtitle: Text((row['vehicle_registration'] ?? 'Not provided').toString())),
                  ListTile(leading: const Icon(Icons.palette_outlined), title: const Text('Colour'), subtitle: Text((row['vehicle_color'] ?? 'Not provided').toString())),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text('Account & verification', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: const Text('Documents'),
                    subtitle: const Text('Upload and review your verification documents'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/documents'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text('Preferences & support', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.settings_outlined),
                    title: const Text('Settings'),
                    subtitle: const Text('Theme, notifications, location and account'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/settings'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.support_agent_outlined),
                    title: const Text('Help & support'),
                    subtitle: const Text('Get help with your account or a trip'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/support'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text('Legal & app information', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.privacy_tip_outlined),
                    title: const Text('Privacy policy'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/privacy'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.article_outlined),
                    title: const Text('Terms & conditions'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/terms'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.info_outline_rounded),
                    title: const Text('About Alvzyo Driver'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/section/about'),
                  ),
                ],
              ),
            ),
          ],
        );
      case 'documents':
        final data = value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
        final docs = data['documents'] as List<dynamic>? ?? [];
        if (docs.isEmpty) return const Text('No driver documents have been uploaded yet.');
        return Column(
          children: docs.map((raw) {
            final row = Map<String, dynamic>.from(raw as Map);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(row['document_type'].toString().replaceAll('_', ' ')),
                subtitle: Text((row['verification_status'] ?? 'pending').toString().replaceAll('_', ' ')),
              ),
            );
          }).toList(),
        );
      case 'support':
        final rows = value is List ? value : const [];
        if (rows.isEmpty) return const Text('You have not submitted a support ticket yet.');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: rows.map((raw) {
            final row = Map<String, dynamic>.from(raw as Map);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.support_agent_outlined),
                title: Text(row['subject']?.toString() ?? 'Support request'),
                subtitle: Text(
                  (row['category']?.toString() ?? 'driver') +
                  ' · ' + (row['status']?.toString() ?? 'open').replaceAll('_', ' ') +
                  (row['admin_response'] is String && (row['admin_response'] as String).isNotEmpty
                    ? '\\nAdmin: ' + row['admin_response'].toString()
                    : ''),
                ),
              ),
            );
          }).toList(),
        );
      case 'earnings':
        final data = value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
        final totals = data['totals'] as Map<String, dynamic>? ?? {};
        final inr = totals['INR'] as Map<String, dynamic>? ?? {};
        return Card(
          child: Column(
            children: [
              ListTile(title: const Text('Completed rides'), trailing: Text((data['completed_ride_count'] ?? 0).toString())),
              ListTile(title: const Text('Total earnings'), trailing: Text(_money(inr['after_commission'] ?? inr['gross_fare']))),
              ListTile(title: const Text('Recent rides'), trailing: Text((data['recent_window_ride_count'] ?? 0).toString())),
            ],
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

    Widget _settingsContent() => ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text('App preferences', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: DropdownButtonFormField<ThemeMode>(
                initialValue: _themeMode,
                decoration: const InputDecoration(labelText: 'App theme', border: InputBorder.none),
                items: const [
                  DropdownMenuItem(value: ThemeMode.system, child: Text('System default')),
                  DropdownMenuItem(value: ThemeMode.light, child: Text('Light')),
                  DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
                ],
                onChanged: (value) async {
                  if (value == null) return;
                  setState(() => _themeMode = value);
                  await DriverThemeController.set(value);
                },
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text('Permissions', style: Theme.of(context).textTheme.titleLarge),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.notifications_active_outlined),
                  title: const Text('Push notifications'),
                  subtitle: Text(_notificationStatus),
                  trailing: _notificationsBusy
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : TextButton(onPressed: _enableNotifications, child: const Text('Enable')),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.location_on_outlined),
                  title: const Text('Location and GPS'),
                  subtitle: Text(_locationStatus),
                  trailing: TextButton(onPressed: _refreshPermissionStatus, child: const Text('Refresh')),
                ),
                ListTile(
                  leading: const Icon(Icons.settings_applications_outlined),
                  title: const Text('Open device app settings'),
                  onTap: _openAppSettings,
                ),
                ListTile(
                  leading: const Icon(Icons.my_location_outlined),
                  title: const Text('Open GPS settings'),
                  onTap: Geolocator.openLocationSettings,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text('Account security', style: Theme.of(context).textTheme.titleLarge),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.logout_rounded),
                  title: const Text('Log out'),
                  onTap: () async {
                    await QuickRideAuth.signOut();
                    if (mounted) context.go('/');
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error),
                  title: Text('Delete account', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  subtitle: const Text('Permanently block sign-in and request account deletion'),
                  trailing: _deletingAccount ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                  onTap: _deletingAccount ? null : _deleteAccount,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text('Information', style: Theme.of(context).textTheme.titleLarge),
          Card(
            child: Column(
              children: [
                ListTile(leading: const Icon(Icons.privacy_tip_outlined), title: const Text('Privacy policy'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/privacy')),
                ListTile(leading: const Icon(Icons.article_outlined), title: const Text('Terms and conditions'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/terms')),
                ListTile(leading: const Icon(Icons.info_outline), title: const Text('About Alvzyo Driver'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/about')),
                ListTile(leading: const Icon(Icons.support_agent_outlined), title: const Text('Help and support'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/support')),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const Center(child: Text('Alvzyo Driver', style: TextStyle(fontWeight: FontWeight.w600))),
          const Center(child: Text('Driver partner app')),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final page = _copy[widget.section] ?? _copy['about']!;
    final signedIn = QuickRideBackend.isInitialized && QuickRideAuth.currentUser != null;
    final needsData = const {'rides', 'earnings', 'documents', 'profile', 'support'}.contains(widget.section);
    final selectedTab = switch (widget.section) {
      'rides' => 1,
      'earnings' => 2,
      'profile' => 3,
      _ => 3,
    };
    return Scaffold(
      bottomNavigationBar: DriverBottomNavigationBar(currentIndex: selectedTab),
      appBar: AppBar(
        title: Text(page.title),
      ),
      body: widget.section == 'settings' ? _settingsContent() : ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text(page.intro, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 14),
          if (needsData && signedIn)
            FutureBuilder<dynamic>(
              future: _data,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: Padding(
                    padding: EdgeInsets.all(20),
                    child: CircularProgressIndicator(),
                  ));
                }
                if (snapshot.hasError) {
                  return Card(
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.cloud_off_outlined, color: Theme.of(context).colorScheme.error),
                      title: const Text('This section could not be loaded'),
                      subtitle: const Text('Your other app sections are still available. Check your connection and retry.'),
                      trailing: IconButton(tooltip: 'Retry', onPressed: () => setState(() => _data = _load()), icon: const Icon(Icons.refresh_rounded)),
                    ),
                  );
                }
                return _liveContent(snapshot.data);
              },
            )
          else if (needsData)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Preview mode · Sign in to view your private ' + page.title.toLowerCase() + ' information.'),
              ),
            ),
          if (!needsData || !signedIn || widget.section == 'settings' || widget.section == 'support' || widget.section == 'privacy' || widget.section == 'about') ...[
            ...page.details.map((detail) => Padding(
                  padding: const EdgeInsets.only(bottom: 13),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.section == 'terms' || widget.section == 'privacy')
                        SizedBox(
                          width: 26,
                          child: Text(
                            '${page.details.indexOf(detail) + 1}.',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                          ),
                        )
                      else
                        const Icon(Icons.check_circle_outline_rounded, size: 19),
                      const SizedBox(width: 10),
                      Expanded(child: Text(detail)),
                    ],
                  ),
                )),
          ],
          if (widget.section == 'support' && signedIn) ...[
            const SizedBox(height: 18),
            Text('Create a support ticket', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            TextField(
              controller: _supportSubject,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Subject'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _supportDescription,
              minLines: 3,
              maxLines: 6,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Describe the issue'),
            ),
            if (_supportMessage != null) ...[
              const SizedBox(height: 8),
              Text(_supportMessage!),
            ],
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _supportSubmitting ? null : _submitDriverSupport,
              icon: _supportSubmitting
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded),
              label: const Text('Submit support ticket'),
            ),
          ],
          if (widget.section == 'profile') ...[
            const SizedBox(height: 18),
            Text('Partner account', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(leading: const Icon(Icons.description_outlined), title: const Text('Documents'), subtitle: const Text('View verification documents and their status'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/documents')),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.settings_outlined), title: const Text('Settings'), subtitle: const Text('Theme, permissions and account security'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/settings')),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.support_agent_outlined), title: const Text('Help & support'), subtitle: const Text('Create a support request and view replies'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/support')),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text('Information & policies', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  ListTile(leading: const Icon(Icons.privacy_tip_outlined), title: const Text('Privacy policy'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/privacy')),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.article_outlined), title: const Text('Terms and conditions'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/terms')),
                  const Divider(height: 1),
                  ListTile(leading: const Icon(Icons.info_outline), title: const Text('About Alvzyo Driver'), trailing: const Icon(Icons.chevron_right), onTap: () => context.push('/section/about')),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: ListTile(leading: const Icon(Icons.help_outline_rounded), title: const Text('Need help with your account?'), subtitle: const Text('Support is available for account, document and ride-related questions.'), trailing: const Icon(Icons.arrow_forward_rounded), onTap: () => context.push('/section/support')),
            ),
          ],
          if (!signedIn && needsData)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: FilledButton.icon(
                onPressed: QuickRideBackend.isInitialized && !_signInBusy ? _signIn : null,
                icon: _signInBusy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login_rounded),
                label: Text(_signInBusy ? 'Signing in…' : 'Sign in with Google'),
              ),
            ),
        ],
      ),
    );
  }
}
