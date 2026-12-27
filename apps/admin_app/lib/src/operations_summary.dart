Map<String, int> summaryCounts(Map metrics) => {
  for (final key in const [
    'requests', 'matched', 'completed', 'failed', 'cancelled',
    'cancelled_after_start', 'matching_over_2m', 'pickup_over_15m',
  ])
    if (metrics[key] is int) key: metrics[key] as int,
};

Future<String?> explainOperations(Map metrics) async {
  final counts = summaryCounts(metrics);
  if (counts['requests'] == null || counts['requests'] == 0) return null;
  return [
    for(final entry in counts.entries)
      "${entry.key.replaceAll('_',' ')} · ${entry.value}"
  ].join('\n');
}
