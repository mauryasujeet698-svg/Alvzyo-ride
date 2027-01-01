import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_driver/src/offer_tones.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main(){
  test('Polling, Realtime and FCM only announce an offer once',(){
    final now=DateTime.utc(2027);
    final history=OfferAlertHistory();
    final expiry=now.add(const Duration(seconds:10));
    expect(history.claim('A',expiry,now),isTrue);
    expect(history.claim('A',expiry,now),isFalse);
    expect(history.claim('A',expiry,now),isFalse);
    expect(history.claim('B',expiry,now),isTrue);
    expect(history.claim('C',expiry,expiry),isFalse);
    expect(history.claim('D',now,expiry),isFalse);
  });
  testWidgets('Driver may preview all three sounds without changing the saved choice',(tester)async{
    SharedPreferences.setMockInitialValues({'driver_offer_tone_alice':'triple_strike','driver_offer_tone_bob':'other'});
    expect(await QuickRideNotifications.offerTone('bob'),'bold_pulse');
    expect(await QuickRideNotifications.offerTone('new'),'bold_pulse');
    final played=<String>[];
    final messenger=tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(OfferTones.channel,(MethodCall call)async{
      if(call.method=='preview')played.add(call.arguments as String);
      return true;
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(OfferTones.channel,null));
    await tester.pumpWidget(const MaterialApp(home:Scaffold(body:OfferToneSetting(uid:'alice'))));
    await tester.pumpAndSettle();
    expect(find.text('Default'),findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked),findsOneWidget);
    for(final name in OfferTones.names.values){
      await tester.tap(find.byTooltip('Preview $name'));
      await tester.pump();
    }
    expect(played,QuickRideNotifications.offerTones);
    expect(await QuickRideNotifications.offerTone('alice'),'triple_strike');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
