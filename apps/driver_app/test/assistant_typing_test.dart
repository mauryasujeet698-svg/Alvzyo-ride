import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_backend/assistant_typing.dart';

void main() {
  test('Only active assistant sends show typing in either app', () {
    for (final role in ['customer', 'driver']) {
      bool show(String phase, {String? action = 'send', bool muted = false}) =>
          expectsAssistantReply(
              role: role, action: action, phase: phase, muted: muted);
      expect(show('AI_ACTIVE'), isTrue);
      expect(show('RESOLVED'), isTrue);
      expect(show('WAITING_FOR_HUMAN'), isTrue);
      expect(show('WAITING_FOR_HUMAN', muted: true), isFalse);
      expect(show('HUMAN_ACTIVE'), isFalse);
      for (final action in [null, 'read', 'older', 'new', 'reply', 'report']) {
        expect(show('AI_ACTIVE', action: action), isFalse);
      }
    }
  });

  testWidgets('Reduced motion keeps a steady ellipsis', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(body: AssistantTyping()),
      ),
    ));
    await tester.pumpAndSettle();
    final dots = find.descendant(
        of: find.byType(AssistantTyping), matching: find.byType(FadeTransition));
    expect(dots, findsNWidgets(3));
    for (final dot in tester.widgetList<FadeTransition>(dots)) {
      expect(dot.opacity.value, 1);
    }
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
