import 'package:quick_ride_backend/assistant_typing.dart';
import 'package:quick_ride_backend/dialog.dart';
import 'dart:async';
import 'package:go_router/go_router.dart';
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
    await _open<void>(context, AlvzyoSupportRequest(id:id,startTurn:false));
  }

  @override
  Widget build(BuildContext context) {
    final entries = <(IconData, String, VoidCallback)>[
      (
        Icons.chat_outlined,
        'Chat with Alvzyo',
        () => _open<void>(context,SupportDialog(role:role)),
      ),
      for (final entry in _topics.entries)
        (
          Icons.help_outline,
          entry.value,
          () => _open<void>(context,SupportDialog(role:role)),
        ),
      (Icons.edit_note, 'Raise a concern', () => _raise(context)),
      (
        Icons.inbox_outlined,
        'My support requests',
        () => _open<void>(context, _Requests(role: role)),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Help & Support'),actions:[if(QuickRideBackend.isInitialized && QuickRideAuth.currentUser!=null) MemoryMenu(role:role,invoke:QuickRideBackend.ai)]),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final (icon, label, action) in entries)
            Card(
              child: ListTile(
                leading: Icon(icon),
                title: icon==Icons.chat_outlined?const AssistantLabel(prefix:'Chat with '):Text(label),
                trailing: const Icon(Icons.chevron_right),
                onTap: action,
              ),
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
    if (_unsafe(description)){setState(()=>_error=_privacy);return;}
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
    appBar: AppBar(title: const AssistantLabel(prefix:'Chat with ')),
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
        if (_category=='safety')
          const Text('For immediate danger in India, call 112. This chat is not an emergency service.'),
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

List<Map<String,dynamic>> chronologicalMessages(List<Map<String,dynamic>> rows){
  final sorted=List<Map<String,dynamic>>.of(rows);
  sorted.sort((a,b){
    final order=DateTime.parse(a['created_at']).compareTo(DateTime.parse(b['created_at']));
    return order==0?a['id'].toString().compareTo(b['id'].toString()):order;
  });
  return sorted;
}

class _ConversationState extends State<AlvzyoSupportRequest>
    with _LiveSupport<AlvzyoSupportRequest> {
  final _scroll = ScrollController();
  int _count = -1;
  static StreamSubscription<dynamic>? _sessionListener;
  @override
  String get ticketId => widget.id;
  @override
  void reload() {
    if(!_busy) _data = _load();
  }

  final _reply = TextEditingController();
  static final _cache=<(String,String),(Map<String,dynamic>,List<Map<String,dynamic>>)>{};
  late final _key=(QuickRideAuth.currentUser?.id??'',widget.id);
  String? _pending;
  late var _data = _load();
  String _messageId = const Uuid().v4();
  bool _busy = false;
  bool _typing = false;
  String? _error;

  Future<(Map<String, dynamic>, List<Map<String, dynamic>>)> _load() async {
    final loaded=await (
      _db().from('ride_support_tickets').select('subject,description,status,ride_id,attachment_path,created_at,app_role').eq('id',widget.id).single(),
      _db().from('ride_support_messages').select('id,author_role,body,created_at').eq('ticket_id',widget.id).order('created_at')
    ).wait;
    final result=(loaded.$1,chronologicalMessages(loaded.$2));
    if(QuickRideAuth.currentUser?.id==_key.$1){
      if(_cache.length>=6) _cache.remove(_cache.keys.first);
      _cache[_key]=result;
    }
    return result;
  }

  @override
  void initState() {
    super.initState();
    _sessionListener??=QuickRideAuth.authStateChanges.listen((_){
      _cache.removeWhere((key,_)=>key.$1!=QuickRideAuth.currentUser?.id);
    });
    _cache.removeWhere((key,_)=>key.$1!=_key.$1);
    if (widget.startTurn) {
      _busy = _typing = true;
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
        final wait=response['retryMinutes'];
        notice = response['error']=='AI limit reached'
          ? 'Message saved for support. AI limit reached. ${wait is int && wait<60?"Try again in about $wait minutes.":"Try again later."}'
          : 'Message saved. Automated support is unavailable. Your request remains in support.';
      }
    } catch (_) {
      notice = 'Message saved. Could not load an automated reply. Pull down to refresh.';
    }
    if (!mounted) return;
    final latest = _load();
    setState(() { _typing=false; _data=latest; });
    try { await latest; } catch (_) { notice='Message saved. Refresh to check for replies.'; }
    if (mounted) setState(() { _busy=false; _pending=null; _error=notice; });
  }

  Future<void> _send(bool reopen, {bool followUp = false}) async {
    if (_busy) return;
    final reply = _reply.text.trim();
    if (_unsafe(reply)){setState(()=>_error=_privacy);return;}
    if (reply.length<2) {
      setState(()=>_error='Write a short message before sending.');
      return;
    }
    setState(() { _busy=true; _typing=followUp; _pending=reply; _error=null; _reply.clear(); });
    final id=_messageId;
    try {
      await _db().rpc('reply_to_support_ticket',params:{
        'p_ticket_id':widget.id,'p_message_id':id,'p_body':reply,'p_reopen':reopen,
      });
    } catch (_) {
      if(mounted) setState(() { _busy=false; _typing=false; _reply.text=reply; _pending=null; _error='Could not send. Check your connection and try again.'; });
      return;
    }

    if(mounted) {
      if(!followUp) setState(()=>_data=_load());
    }
    if(followUp) {
      await _answer(id);
    } else if(mounted) {
      setState((){_busy=false; _pending=null;});
    }
    _messageId=const Uuid().v4();
  }

  Widget _bubble(String body, bool mine, dynamic stamp) {
    final time=DateTime.tryParse(stamp.toString())?.toLocal();
    final now=DateTime.now();
    final day=time==null?'':DateUtils.isSameDay(time,now)?'Today':DateUtils.isSameDay(time,DateTime(now.year,now.month,now.day-1))?'Yesterday':MaterialLocalizations.of(context).formatMediumDate(time);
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
          if(!mine) ai?AssistantLabel(style:Theme.of(context).textTheme.labelMedium):Text('Alvzyo Support',style:Theme.of(context).textTheme.labelMedium),
          SelectableText(ai?body.replaceFirst(RegExp(r'^\[AI\] [^·]+ · '),''):body),
          Text(time==null?'Sending…':'$day · ${TimeOfDay.fromDateTime(time).format(context)}',style:Theme.of(context).textTheme.labelSmall),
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
    appBar: AppBar(title: const AssistantLabel(prefix:'Chat with ')),
    body: FutureBuilder(
      future: _data,
      initialData: _cache[_key],
      builder: (context, snapshot) {
        if (snapshot.hasError)
          return Center(
            child: TextButton(
              onPressed: () => setState(reload),
              child: const Text('Could not load this support request. Retry'),
            ),
          );
        if (!snapshot.hasData)
          return _typing ? const AssistantTyping() : const Center(child: CircularProgressIndicator());
        if(QuickRideAuth.currentUser?.id!=_key.$1) return const SizedBox.shrink();
        final (ticket, messages) = snapshot.data!;
        final count=messages.length+(_pending==null?0:1);
        if (_count != count) {
          _count = count;
          if (_busy || !_scroll.hasClients || _scroll.position.extentBefore < 160) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _scroll.hasClients)
                _scroll.jumpTo(0);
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
            reverse:true,
            controller: _scroll,
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              _bubble(ticket['description'].toString(),true,ticket['created_at']),
              if (ticket['attachment_path'] case final String path)
                TextButton(
                  onPressed: () => _viewAttachment(path),
                  child: const Text('View screenshot'),
                ),
              for(final message in messages)
                _bubble(message['body'].toString(), message['author_role']=='owner',message['created_at']),
              if(_pending!=null && !messages.any((m)=>m['id']==_messageId)) _bubble(_pending!,true,null),
              if(_typing) const AssistantTyping(),
              if(!_busy && !automated) Center(child:Text(supportStatus(ticket['status']))),
            ].reversed.toList(),
          ))),
          if(ticket['app_role']=='customer' && RegExp(r'book|बुक',caseSensitive:false).hasMatch(_pending??ticket['description'].toString()))
            TextButton.icon(icon:const Icon(Icons.local_taxi),label:const Text('Open booking'),onPressed:()=>context.push('/book')),
          if(RegExp(r'track|last ride|history|previous|पिछली|ट्रैक',caseSensitive:false).hasMatch(ticket['description'].toString()))
            TextButton(onPressed:()=>context.go(ticket['app_role']=='driver'?'/section/rides':'/my-rides'),child:const Text('Open My Rides')),
          if(_error!=null) Padding(padding:const EdgeInsets.all(8),child:Text(_error!)),
          Padding(padding:const EdgeInsets.all(12),child:Row(children:[
            Expanded(child:TextField(
              controller:_reply,enabled:!_busy,maxLength:4000,maxLines:4,minLines:1,
              decoration:InputDecoration(counterText:'',border:const OutlineInputBorder(),
                hintText:'Message'),
            )),
            IconButton.filled(tooltip:'Send reply',icon:const Icon(Icons.send),
              onPressed:_busy?null:()=>_send(reopen,followUp:automated)),
          ])),
        ]));
      },
    ),
  );
}

const _privacy='Remove passwords, tokens, card details and verification codes before sending.';
bool _unsafe(String text)=>RegExp(r'(?:otp|password|token|passcode|ride pin|pickup pin|cvv|पासवर्ड|ओटीपी)\s*(?:is|hai|:|=)?\s*[a-z0-9_-]{3,}|(?:\d[ -]?){13,}|[a-z0-9_-]{32,}',caseSensitive:false).hasMatch(text);
