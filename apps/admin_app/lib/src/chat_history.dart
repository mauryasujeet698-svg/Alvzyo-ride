import 'dart:async';
import 'package:flutter/material.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';

Future<List<Map>> chatRows(String mode,{String? chat,String search='',int offset=0}) async {
  final data=await QuickRideBackend.ai({'action':'history','mode':mode,'chat':chat,
    'search':search,'offset':offset});
  if(data['rows'] is! List) throw StateError('Chat unavailable');
  return (data['rows'] as List).cast<Map>();
}

class ChatHistory extends StatefulWidget {
  const ChatHistory({super.key});
  @override
  State<ChatHistory> createState()=>_HistoryState();
}
class _HistoryState extends State<ChatHistory>{
  final search=TextEditingController();
  final rows=<Map>[];
  Timer? debounce;
  int epoch=0;
  bool loading=false,more=false,failed=false;
  @override
  void initState(){super.initState();load();}
  @override
  void dispose(){debounce?.cancel();search.dispose();super.dispose();}
  Future<void> load({bool append=false}) async {
    final current=++epoch;
    setState((){loading=true;failed=false;});
    try{
      final page=await chatRows('list',search:search.text.trim(),offset:append?rows.length:0);
      if(!mounted||epoch!=current)return;
      if(!append) rows.clear(); rows.addAll(page);more=page.length==20;
    } catch(_){if(current==epoch)failed=true;}
    finally{if(mounted && current==epoch)setState(()=>loading=false);}
  }
  Future<void> edit(Map row,String mode) async{
    final deleting=mode=='delete';
    String title=row['title'];
    final agreed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(deleting?'Delete this conversation?':'Rename conversation'),
      content:deleting?const Text('The conversation and associated memories will be removed. Action audit metadata is retained.'):
        TextFormField(initialValue:title,maxLength:80,onChanged:(value)=>title=value.trim()),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(deleting?'Delete':'Save')),
      ]));
    if(agreed!=true||!mounted||title.isEmpty)return;
    try{
      final result=await QuickRideBackend.ai({'action':'history','mode':mode,'chat':row['id'],'title':title});
      if(!mounted)return;
      if(result['saved']!=true)throw StateError('Update failed');
      await load();
    }catch(_){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Could not update history.')));}
  }
  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const AssistantLabel(suffix:' · History'),actions:[
      IconButton(tooltip:'New chat',onPressed:()=>Navigator.pop(context,''),icon:const Icon(Icons.add_comment_outlined))]),
    body:SafeArea(child:RefreshIndicator(onRefresh:()=>load(),child:ListView(physics:const AlwaysScrollableScrollPhysics(),padding:const EdgeInsets.all(12),children:[
      TextField(controller:search,maxLength:100,decoration:const InputDecoration(hintText:'Search conversations',prefixIcon:Icon(Icons.search)),onChanged:(_){
        debounce?.cancel();debounce=Timer(const Duration(milliseconds:400),()=>load());
      }),
      for(final row in rows)ListTile(
        title:Text(row['title'],maxLines:1,overflow:TextOverflow.ellipsis),
        subtitle:Text("${MaterialLocalizations.of(context).formatMediumDate(DateTime.parse(row['changed']).toLocal())} · ${row['preview']??''}",maxLines:2,overflow:TextOverflow.ellipsis),
        onTap:loading||row['id'] is! String?null:()=>Navigator.pop<String>(context,row['id'] as String),
        trailing:PopupMenuButton<String>(onSelected:(action)=>edit(row,action),itemBuilder:(_)=>const [
          PopupMenuItem(value:'rename',child:Text('Rename')),
          PopupMenuItem(value:'delete',child:Text('Delete'))])),
      if(loading)const LinearProgressIndicator()
      else if(failed)TextButton(onPressed:()=>load(),child:const Text('Retry loading history'))
      else if(more)TextButton(onPressed:()=>load(append:true),child:const Text('Load older conversations'))
      else if(rows.isEmpty)const Center(child:Text('No conversations found')),
    ]))));
}
