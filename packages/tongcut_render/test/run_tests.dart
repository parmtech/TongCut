/// Offline test runner for tongcut_render (no package:test needed).
///
/// Usage: `dart test/run_tests.dart` — prints the exact tally and
/// exits non-zero on any failure.
library;

import 'dart:io';

import 'harness.dart';
import 'suites/canvas_suite.dart';
import 'suites/colour_grade_suite.dart';
import 'suites/compiler_suite.dart';
import 'suites/ir_suite.dart';
import 'suites/library_preview_suite.dart';
import 'suites/motion_suite.dart';
import 'suites/preview_parity2_suite.dart';
import 'suites/preview_parity_suite.dart';
import 'suites/preview_suite.dart';
import 'suites/shader_suite.dart';
import 'suites/validation_suite.dart';

void main() {
  final harness = Harness();
  registerIrSuite(harness);
  registerCanvasSuite(harness);
  registerValidationSuite(harness);
  registerCompilerSuite(harness);
  registerColourGradeSuite(harness);
  registerPreviewSuite(harness);
  registerPreviewParitySuite(harness);
  registerPreviewParity2Suite(harness);
  registerShaderSuite(harness);
  registerMotionSuite(harness);
  registerLibraryPreviewSuite(harness);
  exit(harness.report());
}
