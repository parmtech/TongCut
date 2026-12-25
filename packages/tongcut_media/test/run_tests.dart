/// Offline test runner for tongcut_media (no package:test needed).
///
/// Usage: `dart test/run_tests.dart` — prints the exact tally and
/// exits non-zero on any failure.
library;

import 'dart:io';

import 'harness.dart';
import 'suites/cache_suite.dart';
import 'suites/ffprobe_suite.dart';
import 'suites/import_suite.dart';
import 'suites/jobs_suite.dart';
import 'suites/model_suite.dart';

void main() {
  final harness = Harness();
  registerModelSuite(harness);
  registerFfprobeSuite(harness);
  registerJobsSuite(harness);
  registerCacheSuite(harness);
  registerImportSuite(harness);
  exit(harness.report());
}
