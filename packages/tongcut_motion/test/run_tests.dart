/// Plain test runner (no package:test dependency; offline).
///
/// Run: dart run test/run_tests.dart
library;

// ignore_for_file: avoid_print

import 'dart:io';

import 'harness.dart';
import 'suites/animation_suite.dart';
import 'suites/keyframes_suite.dart';
import 'suites/speed_suite.dart';
import 'suites/transition_suite.dart';
import 'suites/xfade_preview_suite.dart';

void main() {
  final h = Harness();
  runSpeedSuite(h);
  runKeyframesSuite(h);
  runTransitionSuite(h);
  runAnimationSuite(h);
  runXfadePreviewSuite(h);
  exitCode = h.report();
}
