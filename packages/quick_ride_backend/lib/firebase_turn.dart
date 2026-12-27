import 'dart:async';
import 'package:flutter/widgets.dart';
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
