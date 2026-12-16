import 'package:flutter/material.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'dart:async';
import 'operations_summary.dart';

const capabilities = {
  'master': 'Master AI',
  'customer': 'Customer support AI',
  'driver': 'Driver support AI',
  'operations': 'Operations analysis',
  'security': 'AI security and health analysis',
  'voice': 'Voice support permission (audio unavailable in this build)',
  'monitor': '24-hour ride monitoring',
  'alerts': 'Operations alerts',
  'assistant': 'Admin AI Assistant',
  'fare': 'Fare management',
  'pincode': 'Pincode management',
  'service': 'Service management',
  'notification': 'Notification actions (self-test only)',
};

class AiScreen extends StatefulWidget {
  const AiScreen({super.key, required this.controls});
  final bool controls;
  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  final prompt = TextEditingController();
  Map panel = {};
  final history = <(String, Object)>[];
  int? area;
  String? problem;
  bool busy = false;
  StreamSubscription<dynamic>? auth;
  String? account;
  @override
  void initState() {
    super.initState();
    if (QuickRideBackend.isInitialized) {
      account = QuickRideAuth.currentUser?.id;
      auth = QuickRideAuth.authStateChanges.listen((_) {
        if (account != QuickRideAuth.currentUser?.id && mounted)
          Navigator.of(context).maybePop();
      });
    }
    _call('panel');
  }

  @override
  void dispose() {
    auth?.cancel();
    prompt.dispose();
    super.dispose();
  }

  Future<void> _call(
    String action, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (busy) return;
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      final response = await QuickRideBackend.ai({'action': action, ...params});
      if (!mounted || account != QuickRideAuth.currentUser?.id) return;
      if (response['error'] != null) {
        setState(() => problem = response['error'].toString());
        return;
      }
      if (action == 'ask') {
        final id = response['confirmation'];
        if (id != null) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('Confirm this change?'),
              scrollable: true,
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(params['request']),
                  const Divider(),
                  _value(response['preview']),
                  const SizedBox(height: 12),
                  const Text(
                    'Expires in five minutes. The server will recheck your permissions and this exact change.',
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('Confirm'),
                ),
              ],
            ),
          );
          if (!mounted ||
              ok != true ||
              account != QuickRideAuth.currentUser?.id)
            return;
          final done = await QuickRideBackend.ai({
            'action': 'confirm',
            'id': id,
          });
          if (!mounted || account != QuickRideAuth.currentUser?.id) return;
          if (done['error'] != null) {
            setState(() => problem = done['error']);
            return;
          }
          history.insert(0, (
            params['request'],
            'Confirmed · ${done['result']}',
          ));
        } else {
          final result = response['result'];
          Object display = result ?? 'No results';
          if (response['summarize'] == true && result is Map) {
            final explanation = await explainOperations(result);
            if (!mounted || account != QuickRideAuth.currentUser?.id) return;
            display = {
              'Gemini summary': explanation ?? 'Summary unavailable. See the counts below.',
              'Ride counts': result,
            };
          }
          history.insert(0, (params['request'], display));
        }
        if (history.length > 10) history.removeLast();
        prompt.clear();
      }
      final next = action == 'panel'
          ? response
          : await QuickRideBackend.ai({'action': 'panel'});
      if (mounted && account == QuickRideAuth.currentUser?.id)
        setState(() => panel = next);
    } catch (_) {
      if (mounted)
        setState(
          () => problem =
              'AI unavailable. Check Admin access and network. Verify any pending action in the audit history before retrying.',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _value(dynamic value) {
    if (value is List)
      return value.isEmpty
          ? const Text('No entries')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final row in value)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: _value(row),
                    ),
                  ),
              ],
            );
    if (value is Map)
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final entry in value.entries)
            if (entry.value != null) ...[
              Text(
                entry.key.toString().replaceAll('_', ' '),
                style: Theme.of(context).textTheme.labelMedium,
              ),
              _value(entry.value),
              const SizedBox(height: 5),
            ],
        ],
      );
    return SelectableText(value.toString());
  }

  @override
  Widget build(BuildContext context) {
    final flags = panel['flags'] as Map? ?? {};
    final enabled = flags['master'] == true && flags['assistant'] == true;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.controls ? 'AI Controls' : 'AI Assistant'),
      ),
      body: RefreshIndicator(
        onRefresh: () => _call('panel'),
        child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (problem != null)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text(problem!),
                  onTap: () => _call('panel'),
                ),
              ),
            if (panel.isNotEmpty) ...[
              Text(
                panel['configured'] == true
                    ? 'Firebase AI Logic · gemini-3.1-flash-lite'
                    : 'Gemini identity missing. Manual operations remain available.',
              ),
              if (panel['monitoringConfigured'] == false)
                const Text('Scheduled reports require a separate server identity.'),
              if (panel['attested'] != true)
                const Text(
                  'App Check enforcement pending Android registration.',
                ),
              const Divider(),
              if (widget.controls) ...[
                for (final entry in capabilities.entries)
                  SwitchListTile(
                    title: Text(entry.value),
                    value: flags[entry.key] == true,
                    onChanged:
                        busy ||
                            (entry.key == 'monitor' && panel['monitoringConfigured'] == false && flags['monitor'] != true) ||
                            (flags[entry.key] != true &&
                                (panel['configured'] != true ||
                                    panel['attested'] != true))
                        ? null
                        : (value) => _call('toggle', {
                            'key': entry.key,
                            'value': value,
                          }),
                  ),
                const Text(
                  'Master AI overrides every switch. Every write needs confirmation. Bulk operations are unavailable here.',
                ),
                ExpansionTile(
                  title: const Text('AI Activity · recent commands and results'),
                  children: [_value(panel['audit'] ?? [])],
                ),
              ] else ...[
                if (!enabled)
                  const Text(
                    'Enable Master AI and Admin AI Assistant in AI Controls.',
                  ),
                if ((panel['areas'] as List?)?.isNotEmpty == true)
                  DropdownButtonFormField<int>(
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Service area for new pincodes',
                    ),
                    items: [
                      for (final item in panel['areas'])
                        DropdownMenuItem<int>(
                          value: item['id'],
                          child: Text("${item['name']} · ${item['city']}"),
                        ),
                    ],
                    onChanged: busy ? null : (id) => area = id,
                  ),
                TextField(
                  controller: prompt,
                  enabled: enabled && !busy,
                  maxLength: 600,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Ask about operations',
                    hintText: 'Show failed searches in the last 24 hours',
                  ),
                ),
                FilledButton.icon(
                  onPressed: busy || !enabled
                      ? null
                      : () => _call('ask', {
                          'request': prompt.text.trim(),
                          'area': area,
                        }),
                  icon: const Icon(Icons.send),
                  label: const Text('Ask Assistant'),
                ),
                const Text(
                  'Try “Show Bike fare in 230001”, “Set Bike fare in 230001 to ₹9/km”, “Add pincode 230001” or “Enable Auto in 230001”.',
                ),
                for (final row in history)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            row.$1,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const Divider(),
                          _value(row.$2),
                        ],
                      ),
                    ),
                  ),
                if (panel['alerts'] != null) ...[
                  const Text('Operations alerts'),
                  _value(panel['alerts']),
                ],
                if (panel['report'] != null)
                  ExpansionTile(
                    title: const Text('Latest 24-hour analysis'),
                    children: [_value(panel['report'])],
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
