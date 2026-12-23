import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';

typedef HistoryItem = Map<String, dynamic>;

List<HistoryItem> mergeHistory(
  List<HistoryItem> rows,
  List<HistoryItem> local,
) {
  final ids = rows.map((row) => row['ref']).toSet();
  final items = [...rows];
  for (final entry in local) {
    final data = entry['data'] as Map? ?? const {};
    if ([
      data['announcement_id'],
      data['offer_id'],
      data['ticket_id'],
    ].any(ids.contains))
      continue;
    items.add({
      ...entry,
      'kind': 'device',
      'occurred_at': entry['received_at'],
    });
  }
  items.sort(
    (a, b) => DateTime.parse(
      b['occurred_at'],
    ).compareTo(DateTime.parse(a['occurred_at'])),
  );
  return items;
}

class DriverHistory extends StatefulWidget {
  const DriverHistory({super.key});
  @override
  State<DriverHistory> createState() => _DriverHistoryState();
}

class _DriverHistoryState extends State<DriverHistory> {
  late final AppLifecycleListener _listener;
  static (String,DateTime,List<HistoryItem>)? _last;
  static StreamSubscription<dynamic>? _auth;
  List<HistoryItem> _rows = [];
  bool _busy = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _auth??=QuickRideAuth.authStateChanges.listen((_){if(_last?.$1!=QuickRideAuth.currentUser?.id)_last=null;});
    final last=_last;
    if(last!=null && last.$1==QuickRideAuth.currentUser?.id &&
        DateTime.now().difference(last.$2)<const Duration(minutes:2)){
      _rows=last.$3;
    }else{_last=null;}
    _listener = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    final user = QuickRideAuth.currentUser?.id;
    if (user == null) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final rows = await QuickRideBackend.client.rpc(
        'driver_notification_history',
      );
      if (mounted && QuickRideAuth.currentUser?.id == user) {
        _rows = List<HistoryItem>.from(rows);
        _last=(user,DateTime.now(),_rows);
      }
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _item(HistoryItem row) {
    final time = DateTime.parse(row['occurred_at']).toLocal();
    final date = MaterialLocalizations.of(context).formatMediumDate(time);
    final clock = TimeOfDay.fromDateTime(time).format(context);
    final id = row['ref'];
    final (icon, path) = switch (row['kind']) {
      'offer' => (Icons.local_taxi_outlined, '/offer/$id'),
      'ride' => (Icons.route_outlined, '/ride/$id/navigation'),
      'support' => (Icons.support_agent, '/support/request/$id'),
      'announcement' => (Icons.campaign_outlined, null),
      _ => (Icons.notifications_outlined, null),
    };
    final open = path != null && row['actionable'] == true;
    return Card(
      child: ListTile(
        leading: Icon(icon),
        title: Text(row['title']),
        subtitle: Text("${row['body']}\n$date · $clock"),
        trailing: open ? const Icon(Icons.chevron_right) : null,
        onTap: open
            ? () async {
                await context.push(path);
                if (mounted) await _load();
              }
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: QuickRideNotifications.inbox,
    builder: (context, local, _) {
      final items = mergeHistory(_rows, local);
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy && _rows.isEmpty) const LinearProgressIndicator(),
            if (_failed)
              ListTile(
                title: const Text('Could not refresh history'),
                trailing: TextButton(
                  onPressed: _load,
                  child: const Text('Retry'),
                ),
              ),
            if (items.isEmpty && !_busy && !_failed)
              const ListTile(
                title: Text('No recent notifications'),
                subtitle: Text(
                  'Ride updates, announcements and support activity will appear here.',
                ),
              ),
            ...items.map(_item),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: const Text('Push notification settings'),
              onTap: () => context.push('/section/settings'),
            ),
          ],
        ),
      );
    },
  );
}
