import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

/// Writes what `integration_test/perf_test.dart` measured to
/// `build/perf.json`, and prints it.
Future<void> main() => integrationDriver(
  responseDataCallback: (data) async {
    final out = File('build/perf.json');
    await out.create(recursive: true);
    await out.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
    // ignore: avoid_print
    print(const JsonEncoder.withIndent('  ').convert(data));
  },
);
