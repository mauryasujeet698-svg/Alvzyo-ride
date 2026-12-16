import 'dart:convert';
import 'package:firebase_ai/firebase_ai.dart';
import 'package:flutter/foundation.dart';

// Only server-authorized aggregate counts reach the client-side model.
// No commands, tools, support text, account identifiers or locations.
Map<String, int> summaryCounts(Map metrics) => {
  for (final key in const [
    'requests', 'matched', 'completed', 'failed', 'cancelled',
    'cancelled_after_start', 'matching_over_2m', 'pickup_over_15m',
    'above_quote_25pct',
  ])
    if (metrics[key] is int) key: metrics[key] as int,
};

Future<String?> explainOperations(Map metrics) async {
  final counts = summaryCounts(metrics);
  if (counts['requests'] == null || counts['requests'] == 0) return null;
  try {
    final model = FirebaseAI.googleAI().generativeModel(
      model: 'gemini-3.1-flash-lite',
      generationConfig: GenerationConfig(maxOutputTokens: 512, temperature: 0.1),
    );
    final reply = await model.generateContent([
      Content.text(
        'Explain these ride counts to a dispatcher in under 70 words. '
        'Mention matching delays and failed searches when present. '
        'Use only supplied evidence. Do not infer causes or claim actions. '
        '${jsonEncode(counts)}',
      ),
    ]).timeout(const Duration(seconds: 8));
    return reply.text?.trim();
  } catch (error) {
    debugPrint('Operations summary unavailable (${error.runtimeType})');
    return null;
  }
}
