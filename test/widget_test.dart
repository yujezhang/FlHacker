import 'package:flutter_test/flutter_test.dart';
import 'package:flhacker/main.dart';

void main() {
  test('relative time formatter handles missing timestamp', () {
    expect(age(0), '');
  });
}
