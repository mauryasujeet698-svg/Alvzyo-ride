import 'package:flutter/material.dart';

/// Reading history, polling and human handovers are not assistant turns.
bool expectsAssistantReply({
  required String role,
  required String? action,
  required Object? phase,
  required bool muted,
}) =>
    (role == 'customer' || role == 'driver') &&
    action == 'send' &&
    !muted &&
    const {'AI_ACTIVE', 'RESOLVED', 'WAITING_FOR_HUMAN'}.contains(phase);

class AssistantTyping extends StatefulWidget {
  const AssistantTyping({super.key});

  @override
  State<AssistantTyping> createState() => _AssistantTypingState();
}

class _AssistantTypingState extends State<AssistantTyping>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  // Only the three dots repaint. The transcript and composer stay still.
  late final _dots = List.generate(3, (i) {
    final offset = 1.0 + i * 1.5;
    return TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween(.25), weight: offset),
      TweenSequenceItem(tween: Tween(begin: .25, end: 1.0), weight: 2),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: .25), weight: 3),
      TweenSequenceItem(tween: ConstantTween(.25), weight: 7 - offset),
    ]).animate(_clock);
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        label: 'Typing',
        liveRegion: true,
        excludeSemantics: true,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('Typing', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(width: 3),
            for (final pulse in _dots)
              FadeTransition(
                opacity: still ? const AlwaysStoppedAnimation(1.0) : pulse,
                child: Container(
                  margin: const EdgeInsets.fromLTRB(2, 5, 2, 0),
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
