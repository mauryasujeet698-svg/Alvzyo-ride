import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

const _topics = <String, String>{
  'ride': 'Help with current or previous rides',
  'payment': 'Payments, fares and refunds',
  'account': 'Account and verification issues',
  'safety': 'Safety and security',
  'technical': 'Technical problems',
};

String supportStatus(Object? status) => switch (status) {
  'open' => 'Submitted',
  'in_progress' => 'In Review',
  'waiting_for_customer' => 'Awaiting Your Reply',
  'resolved' => 'Resolved',
  'closed' => 'Closed',
  _ => 'Pending',
};

const _customerAnswers = <String, Map<String, String>>{
  'ride': {
    'Where is my driver?':
        'Open My Rides and choose Track Ride. The location updates when the driver sends a fresh GPS fix.',
    'Where is my pickup PIN?':
        'Open Track Ride to see your four-digit pickup PIN. Share it only with your assigned driver at pickup.',
  },
  'payment': {
    'Why did my fare change?':
        'Open the completed ride and compare the final fare with your estimate. If an amount looks incorrect, attach the ride and a screenshot to a support request.',
    'How do I request a refund?':
        'Select Raise a concern and attach the completed ride. Do not include card numbers, PINs or passwords.',
  },
  'account': {
    'Which account should I use?':
        'Sign in with the same Google account you used to book your ride.',
  },
  'safety': {
    'I need help right now':
        'If you are in immediate danger in India, call 112. Support requests are reviewed separately and are not an emergency response channel.',
  },
  'technical': {
    'Why is the map out of date?':
        'Check your data connection and device location settings. Reopen Track Ride to request the latest status.',
    'Why are notifications missing?':
        'Allow notifications in device app settings, then return to Alvzyo Rides.',
  },
};

const _driverAnswers = <String, Map<String, String>>{
  'ride': {
    'Why am I missing offers?':
        'Check GPS accuracy, notification permission and your approved service area. Offline offers depend on a recent location and a registered device.',
    'How do I start a trip?':
        'Mark that you arrived, then ask the customer for their four-digit pickup PIN and enter it on the active trip screen.',
  },
  'payment': {
    'Where can I review earnings?':
        'Open Earnings and select a completed ride. Raise a concern with the ride if an amount is incorrect.',
  },
  'account': {
    'Where can I check verification?':
        'Open Documents to review verification and any requested documents. Raise a concern if you need help with a decision.',
  },
  'safety': {
    'What should I do in an emergency?':
        'If you are in immediate danger in India, call 112. Contact Alvzyo Support separately when it is safe to do so.',
  },
  'technical': {
    'Why is my GPS unavailable?':
        'Allow precise location in device app settings, enable GPS and wait for an accurate fix in an open area.',
    'Why are notifications missing?':
        'Allow notifications in device app settings. Return to the app and open the driver dashboard.',
  },
};

final _db = () => QuickRideBackend.client;

Future<T?> _open<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

class AlvzyoSupportCentre extends StatelessWidget {
  const AlvzyoSupportCentre({
    super.key,
    required this.role,
    this.initialRideId,
  });
  final String role;
  final String? initialRideId;

  Future<void> _raise(
    BuildContext context, {
    String category = 'ride',
    String description = '',
  }) async {
    if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sign in to submit a support request.')),
      );
      return;
    }
    final id = await _open<String>(
      context,
      _RequestForm(
        role: role,
        category: category,
        description: description,
        initialRideId: initialRideId,
      ),
    );
    if (id == null || !context.mounted) return;
    final track = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Thank you for reaching out!'),
        content: const Text(
          "Your experience matters to us. Your support request has been successfully submitted. We're here to help, and you can follow the progress of your request anytime from My Support Requests.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Done'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Track my request'),
          ),
        ],
      ),
    );
    if (track == true && context.mounted)
      await _open<void>(context, AlvzyoSupportRequest(id: id));
  }

  @override
  Widget build(BuildContext context) {
    final entries = <(IconData, String, VoidCallback)>[
      (
        Icons.chat_outlined,
        'Chat with Alvzyo',
        () => _open<void>(context, _SupportChat(role: role, escalate: _raise)),
      ),
      for (final entry in _topics.entries)
        (
          Icons.help_outline,
          entry.value,
          () => _open<void>(
            context,
            _SupportChat(role: role, category: entry.key, escalate: _raise),
          ),
        ),
      (Icons.edit_note, 'Raise a concern', () => _raise(context)),
      (
        Icons.inbox_outlined,
        'My support requests',
        () => _open<void>(context, _Requests(role: role)),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Help & Support')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final (icon, label, action) in entries)
            Card(
              child: ListTile(
                leading: Icon(icon),
                title: Text(label),
                trailing: const Icon(Icons.chevron_right),
                onTap: action,
              ),
            ),
        ],
      ),
    );
  }
}

class _SupportChat extends StatefulWidget {
  const _SupportChat({
    required this.role,
    this.category,
    required this.escalate,
  });
  final String role;
  final String? category;
  final Future<void> Function(
    BuildContext, {
    String category,
    String description,
  })
  escalate;

  @override
  State<_SupportChat> createState() => _SupportChatState();
}

class _SupportChatState extends State<_SupportChat> {
  final _conversation = <(String, String)>[];
  String? _topic;

  @override
  Widget build(BuildContext context) {
    final category = widget.category ?? _topic;
    final answers = (widget.role == 'driver'
        ? _driverAnswers
        : _customerAnswers)[category];
    return Scaffold(
      appBar: AppBar(
        title: Text(_topics[widget.category] ?? 'Chat with Alvzyo'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const ListTile(
            leading: Icon(Icons.support_agent),
            title: Text('How can we help? Choose a question below.'),
          ),
          if (widget.category == null)
            DropdownButtonFormField<String>(
              initialValue: _topic,
              decoration: const InputDecoration(labelText: 'Topic'),
              items: _topics.entries
                  .map(
                    (entry) => DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                  )
                  .toList(),
              isExpanded: true,
              onChanged: (value) => setState(() => _topic = value),
            ),
          for (final (question, answer) in _conversation)
            Card(
              child: ListTile(title: Text(question), subtitle: Text(answer)),
            ),
          for (final entry
              in answers?.entries ??
                  const Iterable<MapEntry<String, String>>.empty())
            OutlinedButton(
              onPressed: () =>
                  setState(() => _conversation.add((entry.key, entry.value))),
              child: Text(entry.key),
            ),
          const SizedBox(height: 16),
          const Text(
            'Send your question for AI assistance when available. Unresolved cases go to the support team. Never include passwords, PINs or card numbers.',
          ),
          FilledButton(
            onPressed: () => widget.escalate(
              context,
              category: category ?? 'ride',
              description: _conversation
                  .map((entry) => 'Question: ${entry.$1}\nAlvzyo: ${entry.$2}')
                  .join('\n\n'),
            ),
            child: const Text('Ask a question or request a person'),
          ),
        ],
      ),
    );
  }
}

class _RequestForm extends StatefulWidget {
  const _RequestForm({
    required this.role,
    required this.category,
    required this.description,
    this.initialRideId,
  });
  final String role;
  final String category;
  final String description;
  final String? initialRideId;

  @override
  State<_RequestForm> createState() => _RequestFormState();
}

class _RequestFormState extends State<_RequestForm> {
  final _subject = TextEditingController();
  final _id = const Uuid().v4();
  late final _description = TextEditingController(text: widget.description);
  late final _rides = _loadRides();
  late String _category = widget.category;
  late String? _rideId = widget.initialRideId;
  PlatformFile? _file;
  String? _storedAttachment;
  bool _busy = false;
  String? _error;

  Future<List<Map<String, dynamic>>> _loadRides() async {
    final user = QuickRideAuth.currentUser;
    if (user == null) return [];
    return _db()
        .from('rides')
        .select('id,status,pickup_address,destination_address')
        .eq(widget.role == 'driver' ? 'driver_id' : 'customer_id', user.id)
        .order('created_at', ascending: false)
        .limit(60);
  }

  Future<void> _attach() async {
    final file = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (!mounted || file.isEmpty) return;
    final length = await file.single.length();
    if (!mounted) return;
    if (length == null || length <= 0 || length > 5 * 1024 * 1024) {
      setState(() => _error = 'Choose a screenshot smaller than 5 MB.');
      return;
    }
    setState(() {
      _file = file.single;
      _storedAttachment = null;
      _error = null;
    });
  }

  Future<void> _submit() async {
    final user = QuickRideAuth.currentUser;
    final subject = _subject.text.trim();
    final description = _description.text.trim();
    if (_busy || user == null) return;
    if (subject.length < 2 || description.length < 2) {
      setState(() => _error = 'Enter a subject and describe the issue.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final file = _file;
      if (file != null && _storedAttachment == null) {
        final extension = file.extension?.toLowerCase() ?? 'png';
        final path = '${user.id}/$_id/${const Uuid().v4()}.$extension';
        final mime = extension == 'png'
            ? 'image/png'
            : extension == 'webp'
            ? 'image/webp'
            : 'image/jpeg';
        await _db().storage
            .from('ride-support')
            .uploadBinary(
              path,
              await file.readAsBytes(),
              fileOptions: FileOptions(contentType: mime),
            );
        _storedAttachment = path;
      }
      final table = _db().from('ride_support_tickets');
      final existing = await table.select('id').eq('id', _id).maybeSingle();
      if (existing == null) {
        await table
            .insert({
              'id': _id,
              'submitted_by': user.id,
              'app_role': widget.role,
              'category': _category,
              'subject': subject,
              'description': description,
              'ride_id': _rideId,
              'attachment_path': _storedAttachment,
            })
            .select('id')
            .single();
      }
      // The durable, owner-scoped ticket always exists before AI is attempted.
      unawaited(
        QuickRideBackend.ai({
          'action': 'support',
          'ticket': _id,
        }).then<void>((_) {}).catchError((Object _) {}),
      );
      if (mounted) Navigator.pop(context, _id);
    } catch (_) {
      if (mounted)
        setState(
          () => _error =
              'Could not submit the request. Check your connection and try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _subject.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Raise a concern')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          initialValue: _category,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Category'),
          items: _topics.entries
              .map(
                (entry) => DropdownMenuItem(
                  value: entry.key,
                  child: Text(entry.value),
                ),
              )
              .toList(),
          onChanged: _busy
              ? null
              : (value) => setState(() => _category = value ?? _category),
        ),
        FutureBuilder(
          future: _rides,
          builder: (context, snapshot) {
            if (snapshot.hasError)
              return const Text('Your rides are temporarily unavailable.');
            final rides = snapshot.data ?? [];
            return DropdownButtonFormField<String>(
              initialValue: rides.any((ride) => ride['id'] == _rideId)
                  ? _rideId
                  : null,
              decoration: const InputDecoration(labelText: 'Ride (optional)'),
              isExpanded: true,
              items: [
                const DropdownMenuItem(child: Text('No ride linked')),
                for (final ride in rides)
                  DropdownMenuItem(
                    value: ride['id'].toString(),
                    child: Text(
                      '${ride['pickup_address']} → ${ride['destination_address']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _rideId = value),
            );
          },
        ),
        TextField(
          controller: _subject,
          enabled: !_busy,
          maxLength: 160,
          decoration: const InputDecoration(labelText: 'Subject'),
        ),
        TextField(
          controller: _description,
          enabled: !_busy,
          minLines: 4,
          maxLines: 8,
          maxLength: 4000,
          decoration: const InputDecoration(labelText: 'Describe the issue'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _attach,
          icon: const Icon(Icons.attach_file),
          label: Text(_file?.name ?? 'Attach screenshot'),
        ),
        if (_error != null) Text(_error!),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Submitting…' : 'Submit request'),
        ),
      ],
    ),
  );
}

class _Requests extends StatefulWidget {
  const _Requests({required this.role});
  final String role;
  @override
  State<_Requests> createState() => _RequestsState();
}

mixin _LiveSupport<T extends StatefulWidget> on State<T> {
  RealtimeChannel? _channel;
  Timer? _refresh;
  AppLifecycleListener? _resume;
  String? get ticketId => null;
  void reload();

  void _schedule() {
    _refresh?.cancel();
    _refresh = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(reload);
    });
  }

  @override
  void initState() {
    super.initState();
    final uid = QuickRideAuth.currentUser?.id;
    if (uid == null || !QuickRideBackend.isInitialized) return;
    _resume = AppLifecycleListener(onResume: _schedule);
    final channel = _db().channel('support-${const Uuid().v4()}');
    _channel = channel;
    channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'ride_support_tickets',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: ticketId == null ? 'submitted_by' : 'id',
        value: ticketId ?? uid,
      ),
      callback: (_) => _schedule(),
    );
    if (ticketId != null) {
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'ride_support_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'ticket_id',
          value: ticketId!,
        ),
        callback: (_) => _schedule(),
      );
    }
    channel.subscribe((status, _) {
      if (status == RealtimeSubscribeStatus.subscribed) _schedule();
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _resume?.dispose();
    if (_channel case final channel?) unawaited(_db().removeChannel(channel));
    super.dispose();
  }
}

class _RequestsState extends State<_Requests> with _LiveSupport<_Requests> {
  @override
  void reload() {
    _tickets = _load();
  }

  late var _tickets = _load();
  Future<List<Map<String, dynamic>>> _load() async {
    final user = QuickRideAuth.currentUser;
    if (!QuickRideBackend.isInitialized || user == null) return [];
    return _db()
        .from('ride_support_tickets')
        .select('id,subject,status')
        .eq('submitted_by', user.id)
        .eq('app_role', widget.role)
        .order('created_at', ascending: false)
        .limit(100);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('My support requests')),
    body: FutureBuilder(
      future: _tickets,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: () => setState(() => _tickets = _load()),
              child: const Text('Could not load requests. Retry'),
            ),
          );
        }
        if (!snapshot.hasData)
          return const Center(child: CircularProgressIndicator());
        final tickets = snapshot.data!;
        if (tickets.isEmpty)
          return const Center(child: Text('No support requests yet.'));
        return ListView(
          children: [
            for (final ticket in tickets)
              ListTile(
                title: Text(ticket['subject'].toString()),
                subtitle: Text(supportStatus(ticket['status'])),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await _open<void>(
                    context,
                    AlvzyoSupportRequest(id: ticket['id'].toString()),
                  );
                  if (mounted) setState(() => _tickets = _load());
                },
              ),
          ],
        );
      },
    ),
  );
}

class AlvzyoSupportRequest extends StatefulWidget {
  const AlvzyoSupportRequest({super.key, required this.id});
  final String id;
  @override
  State<AlvzyoSupportRequest> createState() => _ConversationState();
}

class _ConversationState extends State<AlvzyoSupportRequest>
    with _LiveSupport<AlvzyoSupportRequest> {
  final _scroll = ScrollController();
  int _count = -1;
  @override
  String get ticketId => widget.id;
  @override
  void reload() {
    _data = _load();
  }

  final _reply = TextEditingController();
  late var _data = _load();
  String _messageId = const Uuid().v4();
  bool _busy = false;
  String? _error;

  Future<(Map<String, dynamic>, List<Map<String, dynamic>>)> _load() async {
    final ticket = await _db()
        .from('ride_support_tickets')
        .select('subject,description,status,ride_id,attachment_path')
        .eq('id', widget.id)
        .single();
    final messages = await _db()
        .from('ride_support_messages')
        .select('author_role,body,created_at')
        .eq('ticket_id', widget.id)
        .order('created_at')
        .order('id');
    return (ticket, messages);
  }

  Future<void> _send(bool reopen, {bool followUp = false}) async {
    final reply = _reply.text.trim();
    if (_busy || reply.length < 2) {
      setState(() => _error = 'Write a short message before sending.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _db().rpc(
        'reply_to_support_ticket',
        params: {
          'p_ticket_id': widget.id,
          'p_message_id': _messageId,
          'p_body': reply,
          'p_reopen': reopen,
        },
      );
      if (followUp) {
        unawaited(
          QuickRideBackend.ai({
            'action': 'support',
            'ticket': widget.id,
            'message': _messageId,
          }).then<void>((_) {}).catchError((Object _) {}),
        );
      }
      _messageId = const Uuid().v4();
      if (mounted) {
        _reply.clear();
        setState(() => _data = _load());
      }
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not send your reply. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _viewAttachment(String path) async {
    try {
      final url = await _db().storage
          .from('ride-support')
          .createSignedUrl(path, 60);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'The screenshot could not be opened.');
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _reply.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Support request')),
    body: FutureBuilder(
      future: _data,
      builder: (context, snapshot) {
        if (snapshot.hasError)
          return Center(
            child: TextButton(
              onPressed: () => setState(reload),
              child: const Text('Could not load this support request. Retry'),
            ),
          );
        if (!snapshot.hasData)
          return const Center(child: CircularProgressIndicator());
        final (ticket, messages) = snapshot.data!;
        if (_count != messages.length) {
          _count = messages.length;
          if (!_scroll.hasClients || _scroll.position.extentAfter < 160) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _scroll.hasClients)
                _scroll.jumpTo(_scroll.position.maxScrollExtent);
            });
          }
        }
        final reopen = ['closed', 'resolved'].contains(ticket['status']);
        return RefreshIndicator(
          onRefresh: () async {
            setState(reload);
            try {
              await _data;
            } catch (_) {
              /* Shown below. */
            }
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            controller: _scroll,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                ticket['subject'].toString(),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              Text(supportStatus(ticket['status'])),
              Card(
                child: ListTile(
                  title: const Text('Your request'),
                  subtitle: Text(ticket['description'].toString()),
                ),
              ),
              if (ticket['attachment_path'] case final String path)
                TextButton(
                  onPressed: () => _viewAttachment(path),
                  child: const Text('View screenshot'),
                ),
              for (final message in messages)
                Card(
                  child: ListTile(
                    title: Text(
                      message['author_role'] == 'admin'
                          ? (message['body'].toString().startsWith('[AI] ')
                                ? 'Alvzyo AI'
                                : 'Alvzyo Support')
                          : 'You',
                    ),
                    subtitle: Text(message['body'].toString()),
                  ),
                ),
              TextField(
                controller: _reply,
                enabled: !_busy,
                maxLength: 4000,
                maxLines: 5,
                minLines: 2,
                decoration: InputDecoration(
                  labelText: reopen
                      ? 'Why should this request be reopened?'
                      : 'Reply',
                ),
              ),
              if (_error != null) Text(_error!),
              if (ticket['status'] == 'resolved' &&
                  messages.length == 1 &&
                  messages.first['body'].toString().startsWith('[AI] '))
                OutlinedButton(
                  onPressed: _busy ? null : () => _send(true, followUp: true),
                  child: const Text('Ask a follow-up question'),
                ),
              FilledButton(
                onPressed: _busy ? null : () => _send(reopen),
                child: Text(reopen ? 'Reopen with a person' : 'Send reply'),
              ),
            ],
          ),
        );
      },
    ),
  );
}
