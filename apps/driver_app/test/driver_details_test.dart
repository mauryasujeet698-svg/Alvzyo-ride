import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_driver/src/driver_phone.dart';
import 'package:quick_ride_driver/src/document_preview.dart';

void main() {
  testWidgets('only ten digits are submitted without a country code', (tester) async {
    final saves = <String>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DriverPhoneDialog(
      current: '+919876543210',
      save: (digits) async { saves.add(digits); },
    ))));
    expect(find.text('9876543210'), findsOneWidget);
    for (final input in ['', '123456789', '12345678901', '123456789a', '0123456789']) {
      await tester.enterText(find.byType(TextFormField), input);
      await tester.tap(find.text('Save'));
      await tester.pump();
    }
    expect(saves, ['0123456789']);
  });

  testWidgets('private file errors stay in the app and allow a fresh download', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(home: DocumentPreview(
      title: 'Insurance',
      load: () async {
        attempts++;
        throw StateError('private URL');
      },
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('private URL'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Insurance'), findsOneWidget);
  });
}
