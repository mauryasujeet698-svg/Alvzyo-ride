import 'package:flutter_test/flutter_test.dart';
import 'package:quick_ride_support/quick_ride_support.dart';
void main(){
  test('Earlier AI reply stays before later owner messages even if UUIDs sort differently',(){
    final rows=chronologicalMessages([
      {'id':'a','created_at':'2026-12-20T10:01:24Z','author_role':'owner'},
      {'id':'z','created_at':'2026-12-20T15:30:42+05:30','author_role':'admin'},
      {'id':'b','created_at':'2026-12-20T10:01:03Z','author_role':'owner'},
    ]);
    expect(rows.map((r)=>r['id']),['z','b','a']);
  });
}
