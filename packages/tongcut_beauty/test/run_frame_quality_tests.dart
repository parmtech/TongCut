/// Slice C frame-quality / face-selection / fps-stats tests.
/// Synthetic fixtures only; no model, no real face, no device.
/// Run: dart test/run_frame_quality_tests.dart (exit 1 on failure)
import 'dart:io';

import 'package:tongcut_beauty/tongcut_beauty.dart';

int _passed = 0;
int _failed = 0;
void check(String name, bool ok) {
  if (ok) {
    _passed++;
  } else {
    _failed++;
    stdout.writeln('FAIL: $name');
  }
}

RgbaImage solid(int w, int h, int r, int g, int b) => RgbaImage(w, h, [
      for (var i = 0; i < w * h; i++) ...[r, g, b, 255],
    ]);

void main() {
  // Lighting classification.
  final dark = assessBeautyFrameQuality(solid(64, 64, 8, 8, 10));
  check('dark frame is low-light', dark.isLowLight);
  check('low-light labelled', dark.label?.contains('Low light') ?? false);
  final mid = assessBeautyFrameQuality(solid(64, 64, 150, 130, 120));
  check('mid frame normal', mid.lighting == BeautyFrameLighting.normal);
  check('normal has no label', mid.label == null);
  final blown = assessBeautyFrameQuality(solid(64, 64, 252, 252, 252));
  check(
    'blown frame overexposed',
    blown.lighting == BeautyFrameLighting.overexposed,
  );
  check('sampling bounded', dark.sampledPixels <= 128 * 128);

  // Face-region sampling: dark background, lit face box => normal.
  final img = solid(100, 100, 5, 5, 5);
  for (var y = 25; y < 75; y++) {
    for (var x = 25; x < 75; x++) {
      final i = (y * 100 + x) * 4;
      img.pixels[i] = 170;
      img.pixels[i + 1] = 140;
      img.pixels[i + 2] = 120;
    }
  }
  final face = syntheticFace(cx: 0.5, cy: 0.5, rx: 0.25, ry: 0.25);
  check(
    'whole dark-bg frame low-light',
    assessBeautyFrameQuality(img).isLowLight,
  );
  check(
    'lit face region normal',
    assessBeautyFrameQuality(img, face: face).lighting ==
        BeautyFrameLighting.normal,
  );

  // Face selection: duplicates, tiny, low-confidence, cap, order.
  final big = syntheticFace(cx: 0.35, rx: 0.25);
  final dup = syntheticFace(cx: 0.36, rx: 0.25);
  final second = syntheticFace(cx: 0.78, rx: 0.16);
  final tiny = syntheticFace(cx: 0.9, cy: 0.15, rx: 0.008, ry: 0.01);
  final lowConf = syntheticFace(cx: 0.15, cy: 0.85, rx: 0.12, confidence: 0.3);
  final sel = selectBeautyFaces([second, dup, tiny, lowConf, big]);
  check('selection keeps 2 faces', sel.selected.length == 2);
  check('largest first', identical(sel.selected.first, big));
  check('duplicate counted', sel.skippedDuplicate == 1);
  check('tiny counted', sel.skippedTiny == 1);
  check('low-conf counted', sel.skippedLowConfidence == 1);
  check('selection notes present', sel.notes.isNotEmpty);

  final many = [
    for (var i = 0; i < 6; i++)
      syntheticFace(cx: 0.12 + i * 0.15, cy: 0.5, rx: 0.06, ry: 0.2),
  ];
  final capped = selectBeautyFaces(many);
  check('cap at 4', capped.selected.length == kBeautyMaxFacesPerFrame);
  check('over-cap counted', capped.skippedOverCap == 2);

  // Out-of-frame face (constructor already rejects non-finite
  // points, so invalid here is a degenerate/off-frame box).
  final offFrame = syntheticFace(cx: 2.5, rx: 0.2);
  check(
    'off-frame face invalid',
    selectBeautyFaces([offFrame]).skippedInvalid == 1,
  );
  check(
    'iou identical = 1',
    faceBoxIou(big.boundingBox, big.boundingBox) > 0.999,
  );
  check(
    'iou disjoint = 0',
    faceBoxIou(big.boundingBox, second.boundingBox) < 0.05,
  );

  // applyBeautyToFrame integration: multi-face + low-light labels.
  final settings = BeautySettings(
    strengths: const {
      BeautyParameter.skinSmooth: 70,
      BeautyParameter.lipstick: 60,
    },
  );
  // applyBeautyToFrame faces are MediaPipe-topology sets
  // (slice G geometry gate); syntheticFace() above is the
  // synthetic-topology fixture for selection-only checks.
  final multi = applyBeautyToFrame(
    syntheticFaceImage(width: 96, height: 96),
    settings,
    faces: [
      convertMediaPipeFace(syntheticMediaPipeFace(cx: 0.35, rx: 0.25)).face,
      convertMediaPipeFace(syntheticMediaPipeFace(cx: 0.78, rx: 0.16)).face,
      convertMediaPipeFace(syntheticMediaPipeFace(cx: 0.36, rx: 0.25)).face,
    ],
  );
  check('multi applied 2', multi.facesApplied == 2);
  check('multi skipped dup', multi.facesSkipped == 1);
  check(
    'multi labelled',
    multi.notes.any((n) => n.contains('applied to 2 faces')),
  );
  final lowLight = applyBeautyToFrame(
    solid(64, 64, 10, 10, 12),
    settings,
    faces: const [],
  );
  check('no-face outcome', lowLight.outcome == BeautyApplyOutcome.noUsableFace);
  check(
    'no-face low-light labelled',
    lowLight.notes.any((n) => n.contains('Low light')),
  );
  check(
    'no-face lighting field',
    lowLight.lighting == BeautyFrameLighting.lowLight,
  );
  final noFace = applyBeautyToFrame(
    syntheticFaceImage(width: 64, height: 64),
    settings,
    faces: const [],
  );
  check(
    'no-face labelled',
    noFace.notes.any((n) => n.contains('No face detected')),
  );

  // FPS stats math.
  final stats = beautyFpsStats([
    for (var i = 1; i <= 10; i++) Duration(milliseconds: i * 10),
  ]);
  check('fps frames', stats.frames == 10);
  check('fps median ~55ms', (stats.medianMs - 55).abs() < 6);
  check('fps p95 >= median', stats.p95Ms >= stats.medianMs);
  check('fps json keys', stats.toJson().containsKey('p95Fps'));
  var threw = false;
  try {
    beautyFpsStats(const []);
  } on ArgumentError {
    threw = true;
  }
  check('fps empty throws', threw);

  stdout.writeln('frame_quality: $_passed passed, $_failed failed');
  if (_failed > 0) exit(1);
}
