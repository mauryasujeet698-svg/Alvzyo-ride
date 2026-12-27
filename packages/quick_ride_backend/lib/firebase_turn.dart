import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// One public, non-personal configuration row per application session.
class AssistantIdentity {
  static const fallback = 'Alvzyo AI';
  static final name = ValueNotifier<String>(fallback);
  static final revision = ValueNotifier<int>(0);
  static StreamSubscription<List<Map<String,dynamic>>>? _rows;
  static void bind(SupabaseClient client) {
    String? owner;
    void attach(String? id) {
      if(id==owner)return;
      owner=id;
      _rows?.cancel();
      name.value=fallback;
      revision.value=0;
      if(id==null)return;
      _rows=client.from('assistant_identity').stream(primaryKey:['singleton']).listen((rows){
        if(owner!=id||rows.isEmpty)return;
        final next=rows.first['name']?.toString().trim();
        if(next!=null&&next.isNotEmpty)name.value=next;
        revision.value=(rows.first['revision'] as num?)?.toInt()??0;
      },onError:(Object _){/* Keep the last public label during reconnect. */});
    }
    attach(client.auth.currentUser?.id);
    client.auth.onAuthStateChange.listen((e)=>attach(e.session?.user.id));
  }
}

class AssistantLabel extends StatelessWidget {
 const AssistantLabel({super.key,this.prefix='',this.suffix='',this.style});
 final String prefix,suffix;
 final TextStyle? style;
 @override
 Widget build(BuildContext context)=>ValueListenableBuilder<String>(
  valueListenable:AssistantIdentity.name,
  builder:(_,name,_)=>Text('$prefix$name$suffix',style:style,overflow:TextOverflow.ellipsis));
}

class MemoryMenu extends StatefulWidget {
  const MemoryMenu({super.key,required this.role,required this.invoke});
  final String role;
  final Future<Map<String,dynamic>> Function(Map<String,dynamic>) invoke;
  @override State<MemoryMenu> createState()=>_MemoryMenuState();
}
class _MemoryMenuState extends State<MemoryMenu> {
  bool loading=false;
  Future<void> manage() async{
    if(loading)return;
    setState(()=>loading=true);
    final owner=Supabase.instance.client.auth.currentUser?.id;
    try {
      final result=await widget.invoke({'action':'memory','mode':'recall','role':widget.role});
      if(!mounted||owner!=Supabase.instance.client.auth.currentUser?.id)return;
      if(result['memory'] is! Map)throw StateError('Unavailable');
      final entries=result['memory'] as Map;
      final selected=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('Saved preferences'),scrollable:true,
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          const Text('Only this account and app role can use these notes. Forgetting a preference leaves conversations intact.'),
          if(entries.isEmpty)const Text('No saved preferences.'),
          for(final item in entries.entries)ListTile(title:Text(item.key.toString()),subtitle:Text(item.value.toString()),
            trailing:IconButton(tooltip:'Forget',icon:const Icon(Icons.delete_outline),onPressed:()=>Navigator.pop(ctx,item.key.toString()))),
        ]),
        actions:[
          if(entries.isNotEmpty)TextButton(onPressed:()=>Navigator.pop(ctx,'reset'),child:const Text('Forget all')),
          TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Close')),
        ],
      ));
      if(!mounted||selected==null||owner!=Supabase.instance.client.auth.currentUser?.id)return;
      final saved=await widget.invoke({'action':'memory','mode':selected=='reset'?'reset':'forget','role':widget.role,'slot':selected});
      if(saved['saved']!=true)throw StateError('Unavailable');
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Memory updated')));
    }catch(_){
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Could not access preferences. Check your session and retry.')));
    }finally{if(mounted)setState(()=>loading=false);}
  }
  @override Widget build(BuildContext context)=>IconButton(tooltip:'Saved preferences',onPressed:loading?null:manage,icon:const Icon(Icons.bookmarks_outlined));
}
