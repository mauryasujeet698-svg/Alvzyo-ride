import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';

class LocationNotice {
  static Future<bool>? _pending;
  static String? _declined;
  static Future<bool> allow(BuildContext context,{bool interactive=false}) async {
    final uid=QuickRideAuth.currentUser?.id;
    if(uid==null || (!interactive && _declined==uid))return false;
    final result=await (_pending??=_show(context,uid).whenComplete(()=>_pending=null));
    return result && uid==QuickRideAuth.currentUser?.id && context.mounted;
  }
  static Future<bool> _show(BuildContext context,String uid) async {
    final prefs=await SharedPreferences.getInstance();
    final key='driver_location_notice_v1_$uid';
    if(prefs.getBool(key)==true)return true;
    await WidgetsBinding.instance.endOfFrame;
    if(!context.mounted || ModalRoute.of(context)?.isCurrent!=true)return false;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('How Alvzyo Driver uses location'),
      content:const SingleChildScrollView(child:Text('Alvzyo Driver collects precise location to match nearby rides, navigate, and share live trip progress with your rider, even when the app is closed or not in use while you are online or on a trip.\n\nWhen you open the dashboard offline or switch offline, a single location fix may be used for nearby offers for up to 15 minutes. You can change access in Android Settings.')),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Not now')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Continue')),
      ],
    ));
    if(ok!=true){_declined=uid;return false;}
    _declined=null;
    await prefs.setBool(key,true);
    return true;
  }
}
