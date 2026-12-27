/// Plain test runner (no package:test dependency; offline).
///
/// Run: dart run test/run_tests.dart
library;

// ignore_for_file: avoid_print

import 'dart:io';

import 'harness.dart';
import 'suites/animation_suite.dart';
import 'suites/ffmpeg_suite.dart';
import 'suites/model_suite.dart';
import 'suites/srt_suite.dart';
import 'suites/vtt_presets_suite.dart';

void main() {
  final h = Harness();
  runModelSuite(h);
  runSrtSuite(h);
  runVttPresetsSuite(h);
  runFfmpegSuite(h);
  runAnimationSuite(h);
  exitCode = h.report();
}
