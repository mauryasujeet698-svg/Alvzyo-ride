import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:quick_ride_customer/src/cancel_reason.dart';

void main(){
  test('search accepts partial, nearby, railway and spelling variants',(){
    for(final entry in const {
      'Pratapgarh':'pratapgarh','nearby hospital':'hospital','Railway station':'railway station',
      'Hazratganj':'hazratganj','Hazratgan':'hazratgan','Hajratganj':'hazratganj',
      'Charbag':'charbagh','Lulu Mall':'lulu mall','Lulu mol':'lulu mall',
      'Prayagraj jn':'prayagraj junction','Prayagraj Junction':'prayagraj junction',
      'Katra Ro':'katra ro','  ':'',
    }.entries){
      expect(QuickRideMaps.normalizeQuery(entry.key),entry.value);
    }
  });
  test('same query coalesces and cancellation invalidates it',()async{
    final session=PlaceSearch();
    int calls=0;
    Future<List<QuickRideSearchResult>> run()=>session.run('a',(_)async{calls++;return <QuickRideSearchResult>[];});
    await Future.wait([run(),run()]);
    expect(calls,1);
    session.cancel();
    await run();
    expect(calls,2);
  });
  test('late and duplicate events cannot reopen terminal rides',(){
    for(final stage in ['accepted','driver_arriving','arrived','in_progress','completed']){
      expect(QuickRideNotifications.advance('trip',stage),isTrue);
      expect(QuickRideNotifications.advance('trip',stage),isFalse);
    }
    for(final stage in ['accepted','arrived','in_progress','cancelled']){
      expect(QuickRideNotifications.advance('trip',stage),isFalse);
    }
    expect(QuickRideNotifications.advance('other','cancelled'),isTrue);
    expect(QuickRideNotifications.advance('other','accepted'),isFalse);
  });
  testWidgets('arrival excludes driver search reason',(tester)async{
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>TextButton(
      onPressed:()=>chooseCancellationReason(context,started:false,stage:'arrived'),child:const Text('Open')))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Cannot locate driver'),findsOneWidget);
    expect(find.textContaining('Waiting too long'),findsNothing);
  });
}
