/// Synthetic beauty fps harness (slice C, blueprint 4.5).
///
/// Measures the CPU reference path (`applyBeautyToFrame`: face
/// selection + frame-quality + pipeline) on synthetic fixture
/// frames at preview/export sizes, 1-face and 2-face. This is a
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
  if (json) stdout.writeln(jsonEncode(results));
}
