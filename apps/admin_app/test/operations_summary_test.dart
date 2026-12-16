import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_admin/src/operations_summary.dart';

void main() {
  test('only allowed aggregate counts can be sent to Firebase AI', () {
    expect(summaryCounts({
      'requests': 8, 'matched': 5, 'failed': 'private data',
      'customer_id': 7, 'pincode': 230001, 'support': {'private': 1},
    }), {'requests': 8, 'matched': 5});
  });
}
