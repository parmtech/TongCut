/// Plain test runner (zero dependencies): `dart run test/run_tests.dart`.
/// Exit code 0 only when every test passes; tally is exact.
library;

// ignore_for_file: avoid_print

import 'dart:io';

import 'harness.dart';
import 'suites/audio_suite.dart';
import 'suites/encoder_matrix_suite.dart';
import 'suites/export_completion_suite.dart';
import 'suites/ffmpeg_args_suite.dart';
import 'suites/job_queue_suite.dart';
import 'suites/presets_capability_suite.dart';

void main() {
  final h = Harness();
  runPresetsCapabilitySuite(h);
  runJobQueueSuite(h);
  runExportCompletionSuite(h);
  runFfmpegArgsSuite(h);
  runAudioSuite(h);
  runEncoderMatrixSuite(h);
  exit(h.report());
}
