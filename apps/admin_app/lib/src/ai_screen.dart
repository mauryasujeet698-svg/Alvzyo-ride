import 'chat_history.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/material.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'dart:async';


const capabilities = {
  'support_actions':'Support replies',
  'identity': 'AI identity management',
  'master': 'Master AI',
  'customer': 'Customer support AI',
  'driver': 'Driver support AI',
  'operations': 'Operations analysis',
  'security': 'AI security and health analysis',
  'voice': 'Voice support permission (audio unavailable in this build)',
  'monitor': '24-hour ride monitoring',
  'alerts': 'Operations alerts',
  'assistant': 'Admin AI Assistant',
  'pincode': 'Pincode management',
  'service': 'Service management',
  'notification': 'Notifications to online drivers',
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

  String chat=const Uuid().v4();
  bool older=false;
  bool restored=false;
  String? pendingNonce,pendingQuestion;
  bool dirty=false;
  void refreshSettings(){
   if(!mounted)return;
   if(busy){dirty=true;return;}
   unawaited(_call('panel'));
  }
  String? problem;
  void _newChat(){
    setState((){chat=const Uuid().v4();restored=false;pendingNonce=null;history.clear();prompt.clear();older=false;problem=null;});
  }
  Future<void> _openChat({bool append=false,String? retry}) async {
    final selected=append?chat:retry??await Navigator.of(context).push<String>(MaterialPageRoute(builder:(_)=>const ChatHistory()));
    if(!mounted || selected==null||account!=QuickRideAuth.currentUser?.id)return;
    if(selected.isEmpty){_newChat();return;}
    setState(()=>busy=true);
    try{
      final rows=await chatRows('open',chat:selected,offset:append?history.length:0);
      if(!mounted || account!=QuickRideAuth.currentUser?.id)return;
      if(!append){history.clear();prompt.clear();chat=selected;problem=null;restored=true;pendingNonce=null;}
      for(final row in rows){
        final Object result=row['result']??row['state']??'Unavailable';
        history.add((row['request'].toString(),row['state']=='proposed'?
          'Previous preview only. Send the request again to confirm a fresh preview.':result));
      }
      older=rows.length==40;
    }catch(_){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:const Text('Could not load this conversation.'),action:SnackBarAction(label:'Retry',onPressed:()=>_openChat(append:append,retry:selected))));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  int? _lastRequestMs;
  bool _needsPermission=false;
  bool busy = false;
  int _generation = 0;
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
    AssistantIdentity.revision.addListener(refreshSettings);
    _call('panel');
  }

  @override
  void dispose() {
    AssistantIdentity.revision.removeListener(refreshSettings);
    auth?.cancel();
    prompt.dispose();
    super.dispose();
  }

  Future<void> _call(
    String action, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (busy) return;
    final generation = ++_generation;
    setState(() {
      busy = true;
      problem = null;
      _needsPermission=false;
    });
    try {
      final elapsed=Stopwatch()..start();
      final response = await QuickRideBackend.ai({'action': action, ...params});
      if (!mounted || generation != _generation || account != QuickRideAuth.currentUser?.id) return;
      _lastRequestMs=elapsed.elapsedMilliseconds;
      if (response['error'] != null) {
        final error=response['error'].toString();
        if(action=='ask' && (error.contains('Gemini')||error.contains('Already submitted')))pendingNonce=null;
        _needsPermission=error=='Capability disabled'||error.endsWith('analysis disabled');
        final service=RegExp(r'servic|disable|enable',caseSensitive:false).hasMatch(prompt.text);
        setState(() => problem = _needsPermission
          ? 'Open AI Controls and enable ${service?'Service management':'the required permission'} before sending this request again. No changes were made.'
          :error);
        return;
      }
      if (action == 'ask') {
        pendingNonce=null;restored=true;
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
            'action': 'confirm','chat':chat,
            'id': id,
          });
          if (!mounted || generation != _generation || account != QuickRideAuth.currentUser?.id) return;
          if (done['error'] != null) {
            setState(() => problem = done['error']);
            return;
          }
          history.insert(0, (
            params['request'],
            {'Confirmed':done['result']},
          ));
        } else {
          final result = response['result'];
          final Object display = result ?? 'No results';
          history.insert(0, (params['request'], display));
        }

        prompt.clear();
        if(id==null) return;
      }
      final next = action == 'panel'
          ? response
          : await QuickRideBackend.ai({'action': 'panel'});
      if (!mounted || generation != _generation || account != QuickRideAuth.currentUser?.id) return;
      if (next['error'] != null) {
        setState(()=>problem='Could not refresh settings. ${next["error"]}');
        return;
      }
      dirty=false;
      if(next['branding']?['name'] is String)AssistantIdentity.name.value=next['branding']['name'];
      setState(() => panel = next);
      if (action == 'toggle' || action == 'branding') {
        final verified = response['saved'] == true && (action == 'toggle'
          ? (next['flags']?[params['key']] == params['value'])
          : (params['branding'] as Map).entries.every((e) => next['branding']?[e.key] == e.value));
        if (!verified) {
          setState(() => problem = 'Could not verify the saved setting. Tap to reload.');
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings saved')));
        }
      }
    } catch (_) {
      if (mounted && generation == _generation)
        setState(
          () => problem =
              'Could not complete the request. Tap to refresh the server settings and check activity before retrying.',
        );
    } finally {
      if (mounted && generation == _generation) {
        setState(() => busy = false);
        if(dirty){dirty=false;refreshSettings();}
      }
    }
  }

  Widget _value(dynamic value) {
    if(value is Map && value.length==1 && value['message']!=null)return Text(value['message'].toString());
    if(value is Map && value['categories'] is List && value['pincode']!=null){
      final rows=value['categories'] as List;
      return Text("Pincode ${value['pincode']}\n${rows.map((r)=>"${r['name']} · ${r['before']==true?'Enabled':'Disabled'} → ${r['after']==true?'Enabled':'Disabled'}").join('\n')}");
    }
    if(value is Map && value.containsKey('requests') && value.containsKey('completed')){
      return Text("${value['requests']} ride requests · ${value['completed']} completed · ${value['cancelled']??0} cancelled");
    }
    if(value is bool)return Text(value?'Yes':'No');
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

  Future<void> _identity() async {
    final fields = Map<String,dynamic>.from(panel['branding']);
    final accepted = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Assistant identity'),scrollable:true,
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        for(final key in ['name','description','admin','customer','driver','tone','reportStyle','voice'])
          TextFormField(initialValue:fields[key],maxLength:key=='name'?32:120,
            decoration:InputDecoration(labelText:const {'name':'Display name','admin':'Admin greeting','customer':'Customer greeting','driver':'Driver greeting','description':'Assistant description','reportStyle':'Report format','tone':'Tone','voice':'Future voice introduction'}[key]),
            onChanged:(v)=>fields[key]=v.trim()),
      ]),actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save')),
      ]));
    if(accepted==true && mounted) await _call('branding',{'branding':fields});
  }

  void _send() {
    if(busy || prompt.text.trim().isEmpty)return;
    final question=prompt.text.trim();
    if(pendingQuestion!=question)pendingNonce=null;
    pendingQuestion=question;
    pendingNonce??=const Uuid().v4();
    _call('ask',{'request':question,'chat':chat,'nonce':pendingNonce,'continuing':restored});
  }

  Widget _chat(bool enabled) {
    
    return Scaffold(
      appBar:AppBar(title:const AssistantLabel(), actions:[
        if(QuickRideBackend.isInitialized) MemoryMenu(role:'admin',invoke:QuickRideBackend.ai),
        IconButton(tooltip:'Chat history',onPressed:busy?null:()=>_openChat(),icon:const Icon(Icons.history)),

        IconButton(tooltip:'New conversation',onPressed:busy?null:_newChat,icon:const Icon(Icons.add_comment_outlined)),
      ]),
      body:SafeArea(child:Column(children:[
        if(busy) const LinearProgressIndicator(),
        if(busy&&prompt.text.isNotEmpty) const Text('Checking your request…'),
        Expanded(child:RefreshIndicator(onRefresh:()async{
          if(busy)return;
          await _call('panel');
          if(mounted&&restored&&prompt.text.isEmpty)await _openChat(retry:chat);
        },child:ListView(physics:const AlwaysScrollableScrollPhysics(),reverse:true,padding:const EdgeInsets.all(16),children:[
          if(problem!=null) ListTile(title:Text(problem!),trailing:_needsPermission?TextButton(onPressed:busy?null:()async{
            await Navigator.of(context).push<void>(MaterialPageRoute(builder:(_)=>const AiScreen(controls:true)));
            if(mounted) await _call('panel');
          },child:const Text('AI Controls')):TextButton(onPressed:busy?null:(){if(prompt.text.isEmpty){_call('panel');}else{_send();}},child:const Text('Retry'))),
          if(busy && prompt.text.isNotEmpty) ListTile(title:Text(prompt.text),
            trailing:TextButton(onPressed:()=>setState((){_generation++; busy=false;}),child:const Text('Stop waiting'))),
          for(final row in history) Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Align(alignment:Alignment.centerRight,child:Card(color:Theme.of(context).colorScheme.primaryContainer,
              child:Padding(padding:const EdgeInsets.all(14),child:Text(row.$1)))),
            const AssistantLabel(),
            Padding(padding:const EdgeInsets.symmetric(vertical:8),child:_value(row.$2)),
          ]),
          if(older)TextButton(onPressed:busy?null:()=>_openChat(append:true),child:const Text('Older messages')),
          if(history.isEmpty && enabled) const AssistantLabel(prefix:'Ask ',suffix:' about rides, services or support.'),
          if(panel.isNotEmpty && !enabled) const Text('Enable Master AI and Admin AI Assistant in AI Controls.'),
        ]))),
        Padding(padding:const EdgeInsets.all(12),child:TextField(
          controller:prompt,enabled:enabled && !busy,maxLength:600,minLines:1,maxLines:4,
          textInputAction:TextInputAction.send,onSubmitted:(_)=>_send(),
          decoration:InputDecoration(hintText:'Message ${AssistantIdentity.name.value}',border:const OutlineInputBorder(),
            suffixIcon:IconButton(tooltip:'Send',onPressed:enabled && !busy?_send:null,icon:const Icon(Icons.send))),
        )),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) {
    final flags = panel['flags'] as Map? ?? {};
    final enabled = flags['master'] == true && flags['assistant'] == true;
    if (!widget.controls) return _chat(enabled);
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
                    ? (panel['serverGemini']==true ? 'Gemini · ${panel['model']} (server)' : 'Local assistant guidance')
                    : 'Gemini identity missing. Manual operations remain available.',
              ),
              if(_lastRequestMs!=null) Text('Last server request · ${_lastRequestMs} ms'),
              if (panel['monitoringConfigured'] == false)
                const Text('Hourly monitoring job is unavailable. Check the server schedule.'),
              ListTile(title:Text(flags['monitor']==true && flags['master']==true && panel['monitoringConfigured']==true?'Monitoring enabled':'Monitoring inactive'),
                subtitle:Text('Last successful check · ${DateTime.tryParse(panel["report"]?["checked"].toString()??"")?.toLocal()??"None yet"}')),
              if(panel['report']!=null)_value(panel['report']),
              if (panel['attested'] != true)
                Text(
                  panel['deviceToken']==true
                    ? 'The server could not verify the Firebase token. Check the registered application IDs.'
                    : 'Play Integrity did not provide an App Check token. Install via Google Play testing and refresh. Settings remain available.',
                ),
              const Divider(),
              ListTile(title:Text(panel['branding']?['name'] ?? AssistantIdentity.fallback), subtitle:const Text('Edit identity and greetings'), trailing:const Icon(Icons.edit), onTap:busy?null:_identity),
              ...[
                for (final entry in capabilities.entries)
                  SwitchListTile(
                    title: Text(entry.value),
                    value: flags[entry.key] == true,
                    onChanged:
                        busy ||
                            (flags[entry.key] != true && (entry.key=='voice' ||
                              (['monitor','alerts'].contains(entry.key) && panel['monitoringConfigured'] != true)))
                        ? null
                        : (value) => _call('toggle', {
                            'key': entry.key,
                            'value': value,
                          }),
                  ),
                const Text(
                  'Master AI overrides every switch. Explicit single-vehicle changes can run immediately. Area and multi-service changes require confirmation.',
                ),
                ExpansionTile(
                  title: const Text('AI Activity · recent commands and results'),
                  children: [_value(panel['audit'] ?? [])],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
