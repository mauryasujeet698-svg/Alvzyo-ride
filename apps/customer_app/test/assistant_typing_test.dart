import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_backend/assistant_typing.dart';

void main() {
  testWidgets('Typing animates three staggered dots without shifting text',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: AssistantTyping()),
    ));
    final label = find.text('Typing');
    final dots = find.descendant(
      of: find.byType(AssistantTyping),
      matching: find.byType(FadeTransition),
    );
    expect(label, findsOneWidget);
    expect(dots, findsNWidgets(3));
    expect(find.bySemanticsLabel('Typing'), findsOneWidget);
    final position = tester.getTopLeft(label);
    List<double> values() => tester
        .widgetList<FadeTransition>(dots)
        .map((dot) => dot.opacity.value)
        .toList();
    await tester.pump(const Duration(milliseconds: 300));
    final first = values();
    expect(first[0], greaterThan(first[1]));
    expect(first[1], greaterThan(first[2]));
    await tester.pump(const Duration(milliseconds: 300));
    expect(values().last, greaterThan(values().first));
    expect(tester.getTopLeft(label), position);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
