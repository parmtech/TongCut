/// Plain test runner (no package:test dependency; offline).
///
/// Run from the package root: dart run test/run_tests.dart
library;

// ignore_for_file: avoid_print

import 'dart:io';

import 'harness.dart';
import 'suites/adjustment_suite.dart';
import 'suites/hsl_curves_wheels_suite.dart';
import 'suites/lut_layer_suite.dart';
import 'suites/mask_chroma_blend_pip_suite.dart';

void main() {
  final h = Harness();
  runAdjustmentSuite(h);
  runHslCurvesWheelsSuite(h);
  runLutLayerSuite(h);
  runMaskChromaBlendPipSuite(h);
  exitCode = h.report();
}
