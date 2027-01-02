/// Offline test runner for tongcut_assets (no package:test needed).
///
/// Usage: `dart test/run_tests.dart` from the package directory —
/// prints the exact tally and exits non-zero on any failure. The
/// manifest suite reads the real pack at ../../assets/starter.
library;

import 'dart:io';

import 'harness.dart';
import 'suites/library_index_suite.dart';
import 'suites/manifest_suite.dart';
import 'suites/music_preset_suite.dart';
import 'suites/perf_suite.dart';
import 'suites/presets_suite.dart';
import 'suites/proxy_suite.dart';

void main() {
  final harness = Harness();
  registerManifestSuite(harness);
  registerMusicPresetSuite(harness);
  registerLibraryIndexSuite(harness);
  registerPresetsSuite(harness);
  registerProxySuite(harness);
  registerPerfSuite(harness);
  exit(harness.report());
}
