import 'dart:async';
import 'package:flutter/material.dart';
import 'quick_ride_backend.dart';

Future<Map<String,dynamic>> accountWindow(String action) async {
 final client=QuickRideBackend.client;
 final id=client.auth.currentUser?.id;
 if(id==null)throw StateError('Sign in first');
 final result=await QuickRideBackend.invoke('delete-account',body:{'action':action}).timeout(const Duration(seconds:12));
 if(client.auth.currentUser?.id!=id)throw StateError('Session changed');
 final data=Map<String,dynamic>.from(result.data as Map);
 if(!['pending','expired','deleted','restored','none'].contains(data['state']))throw StateError('Account service unavailable');
 return data;
}

class AccountWindow extends StatefulWidget {
 const AccountWindow({super.key,required this.child,required this.signOut});
 final Widget child;
 final Future<void> Function() signOut;
 @override
 State<AccountWindow> createState()=>_AccountWindowState();
}
class _AccountWindowState extends State<AccountWindow> with WidgetsBindingObserver {
 StreamSubscription<dynamic>? sub;
 String? owner;
 Map<String,dynamic>? pending;
 bool busy=false;
 String? error;
 int generation=0;
 @override
 void initState(){
  super.initState();
  if(!QuickRideBackend.isInitialized)return;
  WidgetsBinding.instance.addObserver(this);
  sub=QuickRideBackend.client.auth.onAuthStateChange.listen((_)=>check());
  check();
 }
 @override
 void didChangeAppLifecycleState(AppLifecycleState state){
  if(state==AppLifecycleState.resumed)check(force:true);
 }
 @override
 void dispose(){WidgetsBinding.instance.removeObserver(this);sub?.cancel();super.dispose();}
 Future<void> check({bool force=false,bool restore=false}) async{
  final uid=QuickRideBackend.client.auth.currentUser?.id;
  if(uid==owner&&(!force||busy))return;
  final run=++generation;
  setState((){
    if(uid!=owner)pending=null;
    owner=uid;busy=uid!=null;error=null;
  });
  if(uid==null)return;
  try{
   final data=await accountWindow(restore?'restore':'status');
   if(!mounted||generation!=run)return;
   setState(()=>pending=['pending','expired','deleted'].contains(data['state'])?data:null);
  }catch(_){
   // A transient status outage must not interrupt an active ride.
   // Protected records remain guarded by the server even on older clients.
   if(mounted&&generation==run&&pending!=null)setState(()=>error='Could not verify your account. Check your connection and retry.');
  }finally{
   if(mounted&&generation==run)setState(()=>busy=false);
  }
 }
 @override
 Widget build(BuildContext context){
  if(pending==null&&error==null)return widget.child;
  final due=DateTime.tryParse(pending?['due_at']?.toString()??'')?.toLocal();
  return Scaffold(body:SafeArea(child:Center(child:SingleChildScrollView(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[
    if(pending!=null)Text(due==null?'The recovery period has ended.':'Account deletion scheduled',style:Theme.of(context).textTheme.headlineSmall),
    if(due!=null)Text('You can restore your Customer and Driver account until ${due.toString().split(".").first} local time. Deletion starts automatically after that time. Signing out keeps the request in place.'),
    if(error!=null)Text(error!),
    if(busy)const LinearProgressIndicator(),
    if(due!=null)FilledButton(onPressed:busy?null:()=>check(force:true,restore:true),child:const Text('Restore account')),
    if(error!=null)TextButton(onPressed:busy?null:()=>check(force:true),child:const Text('Retry')),
    TextButton(onPressed:busy?null:widget.signOut,child:const Text('Sign out')),
  ])))));
 }
}
