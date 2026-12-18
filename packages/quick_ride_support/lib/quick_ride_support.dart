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
    await _open<void>(context, AlvzyoSupportRequest(id:id,startTurn:true));
  }

  @override
  Widget build(BuildContext context) {
    final entries = <(IconData, String, VoidCallback)>[
      (
        Icons.chat_outlined,
        'Chat with Alvzyo',
        () => _raise(context),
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
            'Ask a follow-up in the same conversation. Never include passwords, PINs or card numbers.',
          ),
          FilledButton(
            onPressed: () => widget.escalate(
              context,
              category: category ?? 'ride',
              description: _conversation
                  .map((entry) => 'Question: ${entry.$1}\nAlvzyo: ${entry.$2}')
                  .join('\n\n'),
            ),
            child: const Text('Ask a question'),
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
    final description = _description.text.trim();
    final subject = String.fromCharCodes(description.runes.take(100)).replaceAll(RegExp(r'\s+'),' ');
    if (_busy || user == null) return;
    if (subject.length < 2 || description.length < 2) {
      setState(() => _error = 'Write a message to begin.');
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

    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Chat with Alvzyo')),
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
          controller: _description,
          enabled: !_busy,
          minLines: 4,
          maxLines: 8,
          maxLength: 4000,
          decoration: const InputDecoration(labelText: 'Message'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _attach,
          icon: const Icon(Icons.attach_file),
          label: Text(_file?.name ?? 'Attach screenshot'),
        ),
        if (_error != null) Text(_error!),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Sending…' : 'Send'),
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
  const AlvzyoSupportRequest({super.key, required this.id,this.startTurn=false});
  final bool startTurn;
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

  @override
  void initState() {
    super.initState();
    if (widget.startTurn) {
      _busy = true;
      unawaited(_answer(null));
    }
  }

  Future<void> _answer(String? message) async {
    String? notice;
    try {
      final response = await QuickRideBackend.ai({
        'action':'support','ticket':widget.id,
        if(message!=null) 'message':message,
      });
      if(response['saved']!=true) {
        notice = 'Message saved. Automated support is unavailable. Your request remains in support.';
      }
    } catch (_) {
      notice = 'Message saved. Could not load an automated reply. Pull down to refresh.';
    }
    if (!mounted) return;
    final latest = _load();
    setState(()=>_data=latest);
    try { await latest; } catch (_) { notice='Message saved. Refresh to check for replies.'; }
    if (mounted) setState(() { _busy=false; _error=notice; });
  }

  Future<void> _send(bool reopen, {bool followUp = false}) async {
    if (_busy) return;
    final reply = _reply.text.trim();
    if (reply.length<2) {
      setState(()=>_error='Write a short message before sending.');
      return;
    }
    setState(() { _busy=true; _error=null; });
    final id=_messageId;
    try {
      await _db().rpc('reply_to_support_ticket',params:{
        'p_ticket_id':widget.id,'p_message_id':id,'p_body':reply,'p_reopen':reopen,
      });
    } catch (_) {
      if(mounted) setState(() { _busy=false; _error='Could not send. Check your connection and try again.'; });
      return;
    }
    _messageId=const Uuid().v4();
    if(mounted) {
      _reply.clear();
      setState(()=>_data=_load());
    }
    if(followUp) {
      await _answer(id);
    } else if(mounted) {
      setState(()=>_busy=false);
    }
  }

  Widget _bubble(String body, bool mine) {
    final ai=!mine && body.startsWith('[AI] ');
    final colors=Theme.of(context).colorScheme;
    return Align(
      alignment:mine ? Alignment.centerRight : Alignment.centerLeft,
      child:Container(
        constraints:BoxConstraints(maxWidth:MediaQuery.sizeOf(context).width*.79),
        margin:const EdgeInsets.symmetric(vertical:6),
        padding:const EdgeInsets.symmetric(horizontal:15,vertical:12),
        decoration:BoxDecoration(color:mine ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius:BorderRadius.circular(18)),
        child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
          if(!mine) Text(ai?'Alvzyo AI':'Alvzyo Support',style:Theme.of(context).textTheme.labelMedium),
          SelectableText(ai?body.replaceFirst(RegExp(r'^\[AI\] [^·]+ · '),''):body),
        ]),
      ),
    );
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
    appBar: AppBar(title: const Text('Chat with Alvzyo')),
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
        final automated = (ticket['status']=='resolved' || ticket['status']=='in_progress') &&
            messages.any((m)=>m['author_role']=='admin') &&
            messages.where((m)=>m['author_role']=='admin').every((m)=>m['body'].toString().startsWith('[AI] '));
        return SafeArea(child:Column(children:[
          Expanded(child:RefreshIndicator(
          onRefresh: () async {
            setState(reload);
            try { await _data; } catch (_) {}
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            controller: _scroll,
            padding: const EdgeInsets.all(16),
            children: [
              _bubble(ticket['description'].toString(),true),
              if (ticket['attachment_path'] case final String path)
                TextButton(
                  onPressed: () => _viewAttachment(path),
                  child: const Text('View screenshot'),
                ),
              for(final message in messages)
                _bubble(message['body'].toString(), message['author_role']=='owner'),
              if(_busy) const LinearProgressIndicator(),
              if(!_busy && !automated) Center(child:Text(supportStatus(ticket['status']))),
            ],
          ))),
          if(_error!=null) Padding(padding:const EdgeInsets.all(8),child:Text(_error!)),
          Padding(padding:const EdgeInsets.all(12),child:Row(children:[
            Expanded(child:TextField(
              controller:_reply,enabled:!_busy,maxLength:4000,maxLines:4,minLines:1,
              decoration:InputDecoration(counterText:'',border:const OutlineInputBorder(),
                hintText:_busy?'Waiting for reply…':'Message'),
            )),
            IconButton.filled(tooltip:'Send reply',icon:const Icon(Icons.send),
              onPressed:_busy?null:()=>_send(reopen,followUp:automated)),
          ])),
        ]));
      },
    ),
  );
}
