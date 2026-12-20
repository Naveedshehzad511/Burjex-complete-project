import 'package:burjex_portal/state/start_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the phone app opens on Quotes once signed in', () {
    expect(kAppStartRoute, '/quotes');
  });
}
