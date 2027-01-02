/// Synthetic beauty fps harness (slice C, blueprint 4.5).
///
/// Measures the CPU reference path (`applyBeautyToFrame`: face
/// selection + frame-quality + pipeline) on synthetic fixture
/// frames at preview/export sizes, 1-face and 2-face, plus
/// slice-I body reshape (face-seeded segmentation warp) and
/// standalone segmentation+cutout on the synthetic moving
/// subject (IoU reported with the timing, so a fast wrong
/// mask cannot look good). This is a
/// host/synthetic measurement only: it does NOT prove real-time
/// performance on any phone/desktop, and the GPU shader preview
/// path is measured separately in the app integration test.
/// Real-device fps remains NOT RUN until measured on hardware.
///
/// Run: dart tool/beauty_fps_harness.dart [--frames N] [--json]
/// Exit 0 always on completed measurement (no fps gate: CI hosts
/// vary; the numbers are recorded, not claimed).
library;

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_beauty/tongcut_beauty.dart';

void main(List<String> args) {
  var frames = 12;
  var json = false;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--json') json = true;
    if (args[i] == '--frames' && i + 1 < args.length) {
      frames = int.tryParse(args[++i]) ?? frames;
    }
  }
  if (frames < 3) frames = 3;

  final settings = BeautySettings(
    strengths: const {
      BeautyParameter.skinSmooth: 70,
      BeautyParameter.blemishRemoval: 50,
      BeautyParameter.faceSlim: 40,
      BeautyParameter.lipstick: 60,
      BeautyParameter.blush: 40,
      BeautyParameter.portraitLight: 40,
    },
    colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
  );

  final results = <Map<String, Object?>>[];
  for (final (w, h) in [(320, 180), (640, 360), (1280, 720)]) {
    for (final faceCount in [1, 2]) {
      final image = syntheticFaceImage(width: w, height: h);
      final faces = faceCount == 1
          ? [convertMediaPipeFace(syntheticMediaPipeFace()).face]
          : [
              syntheticFace(cx: 0.32, rx: 0.20),
              syntheticFace(cx: 0.70, rx: 0.18),
            ];
      // Warm-up (JIT) not counted.
      applyBeautyToFrame(image, settings, faces: faces);
      final durations = <Duration>[];
      var applied = 0;
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        final r = applyBeautyToFrame(image, settings, faces: faces);
        sw.stop();
        durations.add(sw.elapsed);
        applied = r.facesApplied;
      }
      final stats = beautyFpsStats(durations);
      results.add({
        'workload': 'cpu-reference applyBeautyToFrame',
        'environment': 'synthetic-host (NOT a device measurement)',
        'width': w,
        'height': h,
        'faces': faceCount,
        'facesApplied': applied,
        ...stats.toJson(),
      });
      if (!json) {
        stdout.writeln(
          'BEAUTY_FPS ${w}x$h faces=$faceCount applied=$applied $stats '
          '[synthetic host, not device]',
        );
      }
    }
  }
  // Slice I body workloads on the moving-subject fixture.
  final bodySettings = BeautySettings(
    strengths: const {
      BeautyParameter.bodySlim: 60,
      BeautyParameter.waistReshape: 60,
      BeautyParameter.legLengthen: 40,
    },
  );
  for (final (w, h) in [(320, 240), (640, 480), (1280, 720)]) {
    final frame = syntheticMovingSubjectFrame(width: w, height: h, t: 0.5);
    final background = [
      syntheticMovingSubjectFrame(width: w, height: h, t: 0),
      syntheticMovingSubjectFrame(width: w, height: h, t: 1),
    ];
    final previous = syntheticMovingSubjectFrame(width: w, height: h, t: 0.38);
    final cx = syntheticSubjectCentreX(0.5);
    final faceBox = (
      left: cx - 0.055,
      top: 0.115,
      right: cx + 0.055,
      bottom: 0.285,
    );
    // Warm-up (JIT) not counted.
    applyBodyReshape(
      frame,
      bodySettings,
      faceBox: faceBox,
      backgroundFrames: background,
      previousFrame: previous,
    );
    final reshapeDurations = <Duration>[];
    var reshapeApplied = false;
    double? reshapeConfidence;
    for (var i = 0; i < frames; i++) {
      final sw = Stopwatch()..start();
      final r = applyBodyReshape(
        frame,
        bodySettings,
        faceBox: faceBox,
        backgroundFrames: background,
        previousFrame: previous,
      );
      sw.stop();
      reshapeDurations.add(sw.elapsed);
      reshapeApplied = r.applied;
      reshapeConfidence = r.mask?.confidence;
    }
    final reshapeStats = beautyFpsStats(reshapeDurations);
    results.add({
      'workload': 'cpu-body-reshape applyBodyReshape',
      'environment': 'synthetic-host (NOT a device measurement)',
      'width': w,
      'height': h,
      'applied': reshapeApplied,
      'segmentationConfidence': reshapeConfidence,
      ...reshapeStats.toJson(),
    });
    if (!json) {
      stdout.writeln(
        'BEAUTY_FPS body-reshape ${w}x$h applied=$reshapeApplied '
        'conf=${reshapeConfidence?.toStringAsFixed(2)} '
        '$reshapeStats [synthetic host, not device]',
      );
    }

    final seed = bodySeedFromFaceBox(
      faceLeft: faceBox.left,
      faceTop: faceBox.top,
      faceRight: faceBox.right,
      faceBottom: faceBox.bottom,
    );
    final segDurations = <Duration>[];
    var iou = 0.0;
    for (var i = 0; i < frames; i++) {
      final sw = Stopwatch()..start();
      final mask = segmentBodyClassicCv(
        frame,
        backgroundFrames: background,
        previousFrame: previous,
        seed: seed,
      );
      applyBodyCutoutEffect(frame, mask, BodyCutoutEffect.backdropBlur, 0.8);
      sw.stop();
      segDurations.add(sw.elapsed);
      iou = bodyMaskIou(
        mask,
        syntheticSubjectGroundTruth(width: w, height: h, t: 0.5),
      );
    }
    final segStats = beautyFpsStats(segDurations);
    results.add({
      'workload': 'cpu-body-segmentation+cutout',
      'environment': 'synthetic-host (NOT a device measurement)',
      'width': w,
      'height': h,
      'iouVsGroundTruth': double.parse(iou.toStringAsFixed(3)),
      ...segStats.toJson(),
    });
    if (!json) {
      stdout.writeln(
        'BEAUTY_FPS body-segmentation ${w}x$h '
        'iou=${iou.toStringAsFixed(3)} $segStats '
        '[synthetic host, not device]',
      );
    }
  }
  if (json) stdout.writeln(jsonEncode(results));
}
