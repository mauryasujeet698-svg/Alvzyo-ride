import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'driver_strings.dart';

class OfferAlertHistory {
  final _seen = <String, DateTime>{};

  bool claim(String id, DateTime expiry, DateTime now) {
    _seen.removeWhere((_, end) => !end.isAfter(now));
    if (id.isEmpty || !expiry.isAfter(now) || _seen.containsKey(id)) return false;
    if (_seen.length >= 256) _seen.remove(_seen.keys.first);
    _seen[id] = expiry;
    return true;
  }
}

class OfferTones {
  static const channel = MethodChannel('alvzyo/offer_tones');
  static final _history = OfferAlertHistory();
  static const names = {
    'bold_pulse': 'Bold Pulse',
    'electric_pulse': 'Electric Pulse',
    'triple_strike': 'Triple Strike',
  };
  static String? _active;
  static Timer? _expiry;

  static Future<void> alert(String id, Object? expiry, {bool opened=false}) async {
    final uid=QuickRideAuth.currentUser?.id;
    final until=DateTime.tryParse(expiry.toString());
    if(uid==null||until==null||!_history.claim('$uid:$id',until,DateTime.now()))return;
    // Android has already delivered the sound for background notifications.
    if(opened||WidgetsBinding.instance.lifecycleState!=AppLifecycleState.resumed)return;
    _expiry?.cancel();
    _active=id;
    _expiry=Timer(until.difference(DateTime.now()),()=>stop(id));
    try{
      final tone=await QuickRideNotifications.offerTone(uid);
      if(uid!=QuickRideAuth.currentUser?.id||_active!=id||
          WidgetsBinding.instance.lifecycleState!=AppLifecycleState.resumed)return;
      await channel.invokeMethod<bool>('play',tone);
    }catch(_){
      if(_active==id && uid==QuickRideAuth.currentUser?.id){
        try{await SystemSound.play(SystemSoundType.alert);}catch(_){}
      }
    }
  }

  static Future<void> stop([String? id]) async {
    if(id!=null&&id!=_active)return;
    _expiry?.cancel();
    _active=null;
    try{await channel.invokeMethod<void>('stop');}catch(_){}
  }

  static Future<void> stopPreview() async {
    try{await channel.invokeMethod<void>('stopPreview');}catch(_){}
  }
}

class OfferToneSetting extends StatefulWidget {
  const OfferToneSetting({super.key,required this.uid});
  final String uid;
  @override
  State<OfferToneSetting> createState()=>_OfferToneSettingState();
}

class _OfferToneSettingState extends State<OfferToneSetting> {
  String? selected;
  bool saving=false;
  @override
  void initState(){
    super.initState();
    QuickRideNotifications.offerTone(widget.uid).then((value){
      if(mounted)setState(()=>selected=value);
    });
  }
  @override
  void dispose(){
    unawaited(OfferTones.stopPreview());
    super.dispose();
  }
  void notice(String text){
    if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(context.tr(text))));
  }
  Future<void> choose(String tone)async{
    if(saving)return;
    setState(()=>saving=true);
    try{
      final synced=await QuickRideNotifications.chooseOfferTone(widget.uid,tone);
      if(mounted)setState(()=>selected=tone);
      if(!synced)notice('Saved on this phone. Background alerts will sync when notifications reconnect.');
    }catch(_){
      notice('Could not save the ringtone. Try again.');
    }finally{
      if(mounted)setState(()=>saving=false);
    }
  }
  Future<void> preview(String tone)async{
    try{
      if(await OfferTones.channel.invokeMethod<bool>('preview',tone)==true)return;
    }catch(_){}
    notice('Preview unavailable. Check notification volume and silent mode.');
  }
  @override
  Widget build(BuildContext context)=>Card(child:Column(children:[
    ListTile(
      leading:const Icon(Icons.notifications_active_outlined),
      title:Text(context.tr('Ride offer ringtone')),
      subtitle:Text(context.tr('New ride requests while online')),
      trailing:saving?const SizedBox.square(dimension:18,child:CircularProgressIndicator(strokeWidth:2)):null,
    ),
    for(final tone in QuickRideNotifications.offerTones)
      ListTile(
        selected:tone==selected,
        leading:Icon(tone==selected?Icons.radio_button_checked:Icons.radio_button_unchecked),
        title:Text(OfferTones.names[tone]!),
        subtitle:tone==QuickRideNotifications.offerTones.first?Text(context.tr('Default')):null,
        onTap:selected==null||saving?null:()=>choose(tone),
        trailing:IconButton(
          icon:const Icon(Icons.play_circle_outline),
          tooltip:'${context.tr("Preview")} ${OfferTones.names[tone]}',
          onPressed:()=>preview(tone),
        ),
      ),
  ]));
}
