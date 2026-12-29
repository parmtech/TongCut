/// Offline test runner for tongcut_core (no package:test needed).
///
/// Usage: `dart test/run_tests.dart` — prints the exact tally and
/// exits non-zero on any failure.
library;

import 'dart:io';

import 'harness.dart';
import 'suites/commands_suite.dart';
import 'suites/format_suite.dart';
import 'suites/keyframes_suite.dart';
import 'suites/media_plugin_suite.dart';
import 'suites/model_suite.dart';
import 'suites/timeline_suite.dart';

void main() {
  final harness = Harness();
  registerModelSuite(harness);
  registerTimelineSuite(harness);
  registerKeyframesSuite(harness);
  registerFormatSuite(harness);
  registerCommandsSuite(harness);
  registerMediaPluginSuite(harness);
  exit(harness.report());
}
