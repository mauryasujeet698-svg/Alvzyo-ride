import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'quick_ride_backend.dart';
import 'assistant_typing.dart';

class SupportDialog extends StatefulWidget {
 const SupportDialog({super.key,required this.role,this.id,this.accept=false});
 final String role;
 final String? id;
 final bool accept;
 @override
 State<SupportDialog> createState()=>_DialogState();
}
class _DialogState extends State<SupportDialog> with WidgetsBindingObserver {
 final editor=TextEditingController();
 final owner=QuickRideBackend.client.auth.currentUser?.id;
 Timer? timer;
 Map data={};
 String? error,nonce,last;
 bool busy=false,agreed=false,typing=false;
 bool get admin=>widget.role=='admin';
 bool get queue=>admin&&widget.id==null;
 int offset=0;
 @override
 void initState(){
  super.initState();
  WidgetsBinding.instance.addObserver(this);
  load(widget.accept?'accept':null);
 }
 @override
 void didChangeAppLifecycleState(AppLifecycleState state){if(state==AppLifecycleState.resumed)load();}
 @override
 void dispose(){WidgetsBinding.instance.removeObserver(this);timer?.cancel();editor.dispose();super.dispose();}
 Future<void> report(Map row) async {
  final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
   title:const Text('Report this AI reply?'),content:const Text('Share this reply with Alvzyo support for review. Your chat stays open.'),
   actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Report'))]));
  if(!mounted||ok!=true||owner!=QuickRideBackend.client.auth.currentUser?.id)return;
  var sent=false;
  try{
   final result=await QuickRideBackend.ai({'action':'dialog','mode':'report','dialog':data['dialog'],'role':widget.role,'seq':row['seq']});
   sent=result['reported']==true;
  }catch(_){}
  if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(sent?'Reply reported for review.':'Could not report. Please retry.')));
 }
 Future<void> load([String? action, String? target])async{
  if(busy||!mounted)return;
  timer?.cancel();
  final send=action=='send'||action=='reply';
  final text=editor.text.trim();
  if(send&&text.isEmpty)return;
  if(send&&!admin&&!agreed&&data['phase']!='HUMAN_ACTIVE'){
   final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
    title:const Text('Use AI assistance?'),
    content:const Text('Alvzyo stores this chat and may send messages, recent context and relevant ride status to Google Gemini for replies. Leave out private codes and payment details. For human support without AI, go back and choose Raise a concern.'),
    actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Agree and send'))]));
   if(!mounted||ok!=true)return;
   agreed=true;
  }
  if(send&&last!=text){last=text;nonce=const Uuid().v4();}
  setState((){
   busy=true;
   error=null;
   typing=expectsAssistantReply(role:widget.role,action:action,
       phase:data['phase'],muted:data['muted']==true);
  });
  try{
   if(owner==null||QuickRideBackend.client.auth.currentUser?.id!=owner)throw StateError('Session');
   final result=await QuickRideBackend.ai({'action':'dialog','mode':action=='older'?'read':action??(queue?'queue':'read'),'role':widget.role,
    'offset':offset,if(action=='older')'before':data['messages'].first['seq'],
    if(action!='new')'dialog':target??widget.id??data['dialog'],if(send)'text':text,if(send)'nonce':nonce});
   if(!mounted)return;
   if(result['error']!=null){error=result['error'];return;}
   if(action=='review'){busy=false;await load();return;}
   if(admin&&!queue&&result['phase']!='HUMAN_ACTIVE'){Navigator.pop(context);return;}
   if(send){editor.clear();last=null;}
   if(result["dialog"]==data["dialog"]&&action!="new"&&data['messages']!=null&&result['messages']!=null){
    final rows={for(final row in [...data['messages'],...result['messages']])row['seq'] as int:row};
    result['messages']=(rows.keys.toList()..sort()).map((k)=>rows[k]).toList();
   }
   data=result;
  }catch(_){error='Connection unavailable. Try again.';}
  finally{
   if(mounted){
    setState((){busy=false;typing=false;});
    if(error==null&&['WAITING_FOR_HUMAN','HUMAN_ACTIVE'].contains(data['phase'])){
      timer=Timer(const Duration(seconds:6),(){if(ModalRoute.of(context)?.isCurrent==true&&WidgetsBinding.instance.lifecycleState==AppLifecycleState.resumed)load();});
    }
   }
  }
 }
 @override
 Widget build(BuildContext context){
 final rows=(data['messages'] as List? ?? []).reversed.toList();
 final items=data['items'] as List? ?? [];
 return Scaffold(appBar:AppBar(title:admin?const Text('Live support'):const AssistantLabel(prefix:'Chat with '),actions:[
 if(!queue&&data.isNotEmpty&&(admin||['AI_ACTIVE','RESOLVED'].contains(data['phase'])))TextButton(onPressed:busy?null:()=>load(admin?'resolve':'new'),child:Text(admin?'Resolve':'New chat'))]),
 body:SafeArea(child:Column(children:[
 if(busy&&!typing)const LinearProgressIndicator(),
 if(error!=null)TextButton(onPressed:()=>load(),child:Text('$error · Retry')),
 if(data['phase']=='WAITING_FOR_HUMAN')Text(data['muted']==true?'Waiting for support · AI paused':'Waiting for support · AI available'),
 if(data['phase']=='HUMAN_ACTIVE')const Text('Human support active'),
 Expanded(child:RefreshIndicator(onRefresh:()=>load(),child:queue?ListView(physics:const AlwaysScrollableScrollPhysics(),children:[
 if(items.isEmpty&&!busy)const ListTile(title:Text('No pending requests')),
 for(final x in items)ListTile(title:Text("${x['priority']==3?'Urgent · ':''}${x['audience']} · ${x['concern']}"),subtitle:Text("${x['phase']} · ${x['changed']}"),
 trailing:Text(x['mine']==true?'Open':x['phase']=='WAITING_FOR_HUMAN'?'Accept':x['phase']=='HUMAN_ACTIVE'?'Assigned':'Reviewed'),
 onTap:busy?null:()async{
 if(x['phase']=='HUMAN_ACTIVE'&&x['mine']!=true)return;
 if(x['mine']==true||x['phase']=='WAITING_FOR_HUMAN'){
 await Navigator.push(context,MaterialPageRoute<void>(builder:(_)=>SupportDialog(role:'admin',id:x['id'],accept:x['mine']!=true)));await load();
 }else{await load('review',x['id']);}
 }),
 if(offset>0)TextButton(onPressed:(){offset-=40;load();},child:const Text('Previous')),
 if(items.length==40)TextButton(onPressed:(){offset+=40;load();},child:const Text('Next')),
 ]):ListView.builder(physics:const AlwaysScrollableScrollPhysics(),reverse:true,itemCount:rows.length+1,itemBuilder:(_,i){
 if(i==rows.length)return rows.length<40?const SizedBox():TextButton(onPressed:()=>load('older'),child:const Text('Older messages'));
 final row=rows[i];final who=row['speaker'];
 return Align(alignment:who==(admin?'support':'user')?Alignment.centerRight:Alignment.centerLeft,child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
 if(who=='ai')const AssistantLabel() else if(who!='system')Text(who=='support'?'Support':'User'),SelectableText(row['body']),if(!admin&&who=='ai')TextButton.icon(onPressed:()=>report(row),icon:const Icon(Icons.flag_outlined,size:16),label:const Text('Report reply'))]))));
 }))),
 if(typing)const AssistantTyping(),
 if(!queue&&data.isNotEmpty)TextField(controller:editor,maxLength:600,enabled:!busy||last==null,decoration:InputDecoration(hintText:'Message',suffixIcon:IconButton(icon:const Icon(Icons.send),onPressed:busy?null:()=>load(admin?'reply':'send'))))
 ])));
 }
}
