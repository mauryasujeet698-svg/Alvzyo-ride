import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_admin/src/chat_history.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';

void main(){
 testWidgets('public identity updates existing headers', (tester) async {
  await tester.pumpWidget(const MaterialApp(home: Scaffold(body: AssistantLabel())));
  AssistantIdentity.name.value='River';
  await tester.pump();
  expect(find.text('River'),findsOneWidget);
  AssistantIdentity.name.value=AssistantIdentity.fallback;
 });
 testWidgets('history handles unavailable sessions and short pages', (tester) async {
  await tester.pumpWidget(const MaterialApp(home:ChatHistory()));
  await tester.pumpAndSettle();
  expect(find.text('Retry loading history'),findsOneWidget);
  expect(find.byType(RefreshIndicator),findsOneWidget);
  await tester.drag(find.byType(ListView),const Offset(0,350));
  await tester.pumpAndSettle();
  expect(tester.takeException(),isNull);
 });
}
