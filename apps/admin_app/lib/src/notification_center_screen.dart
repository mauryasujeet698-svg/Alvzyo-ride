import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'package:flutter/material.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'admin_navigation_drawer.dart';
import 'admin_bottom_navigation.dart';

class AdminNotificationCenterScreen extends StatefulWidget {
  const AdminNotificationCenterScreen({super.key});

  @override
  State<AdminNotificationCenterScreen> createState() =>
      _AdminNotificationCenterScreenState();
}

class _AdminNotificationCenterScreenState
    extends State<AdminNotificationCenterScreen> {
  final _title = TextEditingController(text: 'Alvzyo Ride test notification');
  final _body = TextEditingController(
    text: 'This is a test notification from the Alvzyo Admin app.',
  );
  final _pincodes = TextEditingController();
  String _availability = 'any';
  final _userIds = TextEditingController();
  String _appRole = 'all';
  String _recipientMode = 'self';
  bool _sending = false;
  String? _error;
  Map<String, dynamic>? _result;

  @override
  void dispose() {
    _pincodes.dispose();
    _title.dispose();
    _body.dispose();
    _userIds.dispose();
    super.dispose();
  }

  Future<void> _receipts(String receipt) async {
    try {
      final response = await QuickRideBackend.invoke(
        'admin-service-areas',
        body: {'action': 'notification_receipts', 'receipt': receipt},
      );
      if (mounted && _result?['receipt'] == receipt)
        setState(() => _result!['acks'] = response.data['count']);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not refresh app acknowledgements.');
    }
  }

  Future<void> _send() async {
    if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null) {
      setState(
        () => _error = 'Sign in with an authorized Admin account first.',
      );
      return;
    }
    if (_title.text.trim().isEmpty || _body.text.trim().isEmpty) {
      setState(() => _error = 'Enter both a notification title and message.');
      return;
    }
    List<String> userIds = const [];
    if (_recipientMode == 'selected') {
      userIds = _userIds.text
          .split(RegExp(r'[\s,;]+'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(growable: false);
      if (userIds.isEmpty) {
        setState(
          () => _error = 'Enter a registered email, phone number or user ID.',
        );
        return;
      }
    }
    if (_recipientMode == 'app_users') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Send to matching accounts?'),
          content: const Text(
            'Select up to 100 matching accounts, prioritizing registered devices. Drivers also receive a history entry even if push is off.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Send notification'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() {
      _sending = true;
      _error = null;
      _result = null;
    });
    try {
      final response = await QuickRideBackend.invoke(
        'admin-service-areas',
        body: {
          'action': 'send_notification',
          'appRole': _appRole,
          'recipientMode': _recipientMode,
          'userIds': userIds,
          'availability': _availability,
          'pincodes': _pincodes.text
              .split(RegExp(r'[\s,;]+'))
              .where((s) => s.isNotEmpty)
              .toList(),
          'title': _title.text.trim(),
          'body': _body.text.trim(),
        },
      );
      final data = Map<String, dynamic>.from(response.data as Map);
      if (!mounted) return;
      setState(() => _result = data);
    } on FunctionException catch (e) {
      if (mounted)
        setState(
          () => _error = switch (e.status) {
            401 || 403 => 'Admin authorization failed. Check your sign-in.',
            400 => 'Check the selected audience and message.',
            _ =>
              'Admin service failed (HTTP ${e.status}). Check the notification history before resending.',
          },
        );
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'No delivery confirmation. Check the connection and history before resending.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasAdminSession =
        QuickRideBackend.isInitialized && QuickRideAuth.currentUser != null;
    return Scaffold(
      drawer: const AdminNavigationDrawer(),
      appBar: AppBar(title: const Text('Notification centre')),
      bottomNavigationBar: const AdminBottomNavigationBar(currentIndex: 3),
      body: RefreshIndicator(onRefresh:()async{
        final receipt=_result?['receipt'];
        if(receipt is String) await _receipts(receipt);
      },child:ListView(physics:const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(18),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.notifications_active_outlined,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Send push notification',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Send a test, targeted message or a limited broadcast through the protected Supabase notification service.',
                  ),
                  const SizedBox(height: 18),
                  ValueListenableBuilder(
                    valueListenable: QuickRideNotifications.registration,
                    builder: (_, value, _) =>
                        Text('This Admin device · $value'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await QuickRideNotifications.requestPermission();
                      } catch (_) {
                        if (mounted)
                          setState(
                            () => _error =
                                'Check notification permission in Android settings.',
                          );
                      }
                    },
                    icon: const Icon(Icons.app_registration),
                    label: const Text('Register this device'),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: _appRole,
                    decoration: const InputDecoration(
                      labelText: 'Application audience',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'customer',
                        child: Text('Alvzyo Customer'),
                      ),
                      DropdownMenuItem(
                        value: 'driver',
                        child: Text('Alvzyo Driver'),
                      ),
                      DropdownMenuItem(value: 'admin', child: Text('Admin')),
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('All three applications'),
                      ),
                    ],
                    onChanged: _sending
                        ? null
                        : (value) =>
                              setState(() => _appRole = value ?? 'customer'),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _recipientMode,
                    decoration: const InputDecoration(labelText: 'Recipients'),
                    items: const [
                      DropdownMenuItem(
                        value: 'self',
                        child: Text('My test devices'),
                      ),
                      DropdownMenuItem(
                        value: 'selected',
                        child: Text('Selected users'),
                      ),
                      DropdownMenuItem(
                        value: 'app_users',
                        child: Text('Matching accounts (max 100)'),
                      ),
                    ],
                    onChanged: _sending
                        ? null
                        : (value) =>
                              setState(() => _recipientMode = value ?? 'self'),
                  ),
                  if (_recipientMode == 'app_users' &&
                      _appRole == 'driver') ...[
                    DropdownButtonFormField<String>(
                      initialValue: _availability,
                      decoration: const InputDecoration(
                        labelText: 'Driver availability',
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'any',
                          child: Text('All drivers'),
                        ),
                        DropdownMenuItem(
                          value: 'online',
                          child: Text('Online'),
                        ),
                        DropdownMenuItem(
                          value: 'offline',
                          child: Text('Offline'),
                        ),
                      ],
                      onChanged: _sending
                          ? null
                          : (v) => setState(() => _availability = v ?? 'any'),
                    ),
                    TextField(
                      controller: _pincodes,
                      decoration: const InputDecoration(
                        labelText: 'Service pincodes (optional)',
                        helperText: 'Separate six-digit pincodes with commas.',
                      ),
                    ),
                  ],
                  if (_recipientMode == 'self') ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Sends to devices registered to the currently signed-in Admin account, filtered by the application audience above.',
                    ),
                  ],
                  if (_recipientMode == 'selected') ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _userIds,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Email, phone number or user ID',
                        hintText: 'Enter registered email or phone number',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextField(
                    controller: _title,
                    maxLength: 100,
                    decoration: const InputDecoration(
                      labelText: 'Notification title',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _body,
                    minLines: 3,
                    maxLines: 5,
                    maxLength: 250,
                    decoration: const InputDecoration(
                      labelText: 'Notification message',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(_error!, style: TextStyle(color: colors.error)),
                  ],
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _sending || !hasAdminSession ? null : _send,
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded),
                      label: Text(_sending ? 'Sending…' : 'Send notification'),
                    ),
                  ),
                  if (!hasAdminSession) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Sign in with an active Admin account to use this tool.',
                      style: TextStyle(color: colors.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_result != null) ...[
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Delivery result',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Matching devices: ${_result!['matched_devices'] ?? 'unknown'}',
                    ),
                    if (_result!['code'] ?? _result!['error']
                        case final String code)
                      Text(code),
                    if (_result!['driver_inbox'] case final int count)
                      Text('Driver history entries: $count'),
                    if (_result!['rejected'] case final int count)
                      Text('Rejected by FCM: $count'),
                    if (_result!['reasons'] case final Map reasons)
                      for (final item in reasons.entries)
                        Text('${item.key} · ${item.value}'),
                    Text('Failed: ${_result!['failed'] ?? 0}'),
                    if (_result!['last_registration'] != null)
                      Text(
                        'Last registration: ${_result!['last_registration']}',
                      ),
                    const Text(
                      'FCM acceptance does not confirm display on a device.',
                    ),
                    if (_result!['receipt'] case final String receipt)
                      TextButton(
                        onPressed: () => _receipts(receipt),
                        child: Text(
                          "Refresh latest app acknowledgements · ${_result!['acks'] ?? '—'}",
                        ),
                      ),
                    Text('Attempted: ${_result!['attempted'] ?? 0}'),
                    Text('Accepted by FCM: ${_result!['sent'] ?? 0}'),
                    Text(
                      'Users targeted: ${_result!['recipient_users'] ?? 'unknown'}',
                    ),
                    if (_result!['truncated'] == true)
                      const Text(
                        'Audience was capped at 100 users. Narrow the audience before sending again.',
                      ),
                    if (_result!['stale_tokens_removed'] != null)
                      Text(
                        'Stale registrations removed: ${_result!['stale_tokens_removed']}',
                      ),
                    if (_result!['message'] is String)
                      Text(_result!['message'].toString()),
                  ],
                ),
              ),
            ),
          ],
        ],
      )),
    );
  }
}
