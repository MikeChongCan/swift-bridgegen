import 'dart:convert';
import 'dart:io';

import 'package:bridge_demo_app/src/checks.dart';
import 'package:flutter_test/flutter_test.dart' hide expect;
import 'package:flutter_test/flutter_test.dart' as test_api show expect;

/// Runs the checks of the app without a window. They call the real Swift library.
void main() {
  test('the checks cover features.json', () {
    final names = jsonDecode(File('../features.json').readAsStringSync());
    test_api.expect([for (final check in checks) check.name], names);
  });
  for (final check in checks) {
    test(check.name, check.run);
  }
}
