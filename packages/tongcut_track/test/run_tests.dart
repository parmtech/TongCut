/// Plain test runner (no package:test dependency; zero-dep package).
/// Run: dart run test/run_tests.dart
library;

// ignore_for_file: avoid_print

import 'dart:io';

import 'harness.dart';
import 'suites/slowmo_reverse_freeze_suite.dart';
import 'suites/stabilization_suite.dart';
import 'suites/tracking_suite.dart';

void main() {
  final harness = Harness();
  stabilizationSuite(harness);
  trackingSuite(harness);
  slowmoReverseFreezeSuite(harness);
  exitCode = harness.report();
}
