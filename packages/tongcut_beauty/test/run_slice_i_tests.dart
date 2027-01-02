/// Slice I tests: classic-CV body segmentation (3.8),
/// body reshape rendered in the shared frame path (4.3,
/// shared 4.4/8.9), fps stats depth (4.5). Synthetic
/// moving-subject fixture with exact ground truth only;
/// no model inference, no real face/footage, no device.
/// Run: dart test/run_slice_i_tests.dart (exit 1 on failure)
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

int diffCount(RgbaImage a, RgbaImage b) {
  var n = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    if (a.pixels[i] != b.pixels[i]) n++;
  }
  return n;
}

BodySeed seedAt(double t) {
  final cx = syntheticSubjectCentreX(t);
  return bodySeedFromFaceBox(
    faceLeft: cx - 0.055,
    faceTop: 0.115,
    faceRight: cx + 0.055,
    faceBottom: 0.285,
  );
}

void main() {
  final background = [
    syntheticMovingSubjectFrame(t: 0),
    syntheticMovingSubjectFrame(t: 1),
  ];

  // --- Segmentation IoU vs exact ground truth -------------
  // Floors sit below measured values (bg+prev+seed
  // 0.91-0.95, seed-only 0.84-0.94, bg-only auto-seed
  // 0.68-0.81 on this fixture) so the test catches
  // regressions, not noise. Fixture proof, not real footage.
  for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
    final frame = syntheticMovingSubjectFrame(t: t);
    final gt = syntheticSubjectGroundTruth(t: t);
    final prev = syntheticMovingSubjectFrame(t: (t - 0.12).clamp(0.0, 1.0));
    final full = segmentBodyClassicCv(
      frame,
      backgroundFrames: background,
      previousFrame: prev,
      seed: seedAt(t),
    );
    check(
      'bg+prev+seed IoU t=$t (${bodyMaskIou(full, gt).toStringAsFixed(3)})',
      bodyMaskIou(full, gt) >= 0.88,
    );
    check('bg+prev+seed usable t=$t', full.usable);
    check(
      'confidence capped t=$t',
      full.confidence <= 0.97 && full.confidence > 0.8,
    );
    final seedOnly = segmentBodyClassicCv(frame, seed: seedAt(t));
    check(
      'seed-only IoU t=$t (${bodyMaskIou(seedOnly, gt).toStringAsFixed(3)})',
      bodyMaskIou(seedOnly, gt) >= 0.80,
    );
    check('seed-only confidence ceiling t=$t', seedOnly.confidence <= 0.75);
    final bgOnly = segmentBodyClassicCv(frame, backgroundFrames: background);
    check(
      'bg-only auto-seed IoU t=$t (${bodyMaskIou(bgOnly, gt).toStringAsFixed(3)})',
      bodyMaskIou(bgOnly, gt) >= 0.65,
    );
    check(
      'bg-only notes label auto-seed t=$t',
      bgOnly.notes.any((n) => n.contains('estimated from changed pixels')),
    );
    final none = segmentBodyClassicCv(frame);
    check('no-evidence not usable t=$t', !none.usable);
    check('no-evidence confidence capped t=$t', none.confidence <= 0.30);
  }

  // Determinism: same inputs, byte-identical mask.
  final frame = syntheticMovingSubjectFrame(t: 0.5);
  final maskA = segmentBodyClassicCv(
    frame,
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
    seed: seedAt(0.5),
  );
  final maskB = segmentBodyClassicCv(
    frame,
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
    seed: seedAt(0.5),
  );
  check(
    'segmentation deterministic',
    maskA.alpha.toString() == maskB.alpha.toString(),
  );
  check(
    'mask bbox tracks subject',
    (maskA.centreX - 0.5).abs() < 0.04 && maskA.bottom > 0.9,
  );

  // Blank frame: seed ellipse must not invent a subject.
  final blank = RgbaImage(160, 120, List<int>.filled(160 * 120 * 4, 200));
  final blankMask = segmentBodyClassicCv(blank, seed: seedAt(0.5));
  check('blank frame mask not usable', !blankMask.usable);

  // --- Cutout effects pixel proof --------------------------
  final gt = syntheticSubjectGroundTruth(t: 0.5);
  // Subject centre (torso) and far background corner.
  const subjectX = 80, subjectY = 52, bgX = 4, bgY = 4;
  check('fixture subject pixel is ground truth',
      gt[subjectY * 160 + subjectX] == 255);
  check('fixture corner is background', gt[bgY * 160 + bgX] == 0);

  final silhouette = applyBodyCutoutEffect(
    frame,
    maskA,
    BodyCutoutEffect.silhouette,
    1.0,
  );
  final so = (subjectY * 160 + subjectX) * 4;
  check(
    'silhouette subject is matte lemon',
    silhouette.pixels[so] > 200 &&
        silhouette.pixels[so + 1] > 190 &&
        silhouette.pixels[so + 2] < 170,
  );
  final bo = (bgY * 160 + bgX) * 4;
  check(
    'silhouette background is carbon',
    silhouette.pixels[bo] < 60 &&
        silhouette.pixels[bo + 1] < 60 &&
        silhouette.pixels[bo + 2] < 70,
  );

  final colourPop = applyBodyCutoutEffect(
    frame,
    maskA,
    BodyCutoutEffect.colourPop,
    1.0,
  );
  check(
    'colour pop keeps subject colour',
    (colourPop.pixels[so] - frame.pixels[so]).abs() <= 12 &&
        (colourPop.pixels[so + 1] - frame.pixels[so + 1]).abs() <= 12,
  );
  final bgSpread = [
    colourPop.pixels[bo],
    colourPop.pixels[bo + 1],
    colourPop.pixels[bo + 2],
  ];
  check(
    'colour pop desaturates background',
    bgSpread.reduce((a, b) => a > b ? a : b) -
            bgSpread.reduce((a, b) => a < b ? a : b) <=
        4,
  );

  final backdrop = applyBodyCutoutEffect(
    frame,
    maskA,
    BodyCutoutEffect.backdropBlur,
    1.0,
  );
  check(
    'backdrop blur keeps subject sharp',
    (backdrop.pixels[so] - frame.pixels[so]).abs() <= 12,
  );
  check(
    'backdrop blur changes background detail',
    diffCount(frame, backdrop) > 0,
  );

  final rim = applyBodyCutoutEffect(
    frame,
    maskA,
    BodyCutoutEffect.rimGlow,
    1.0,
  );
  check('rim glow changes edge pixels', diffCount(frame, rim) > 0);
  check(
    'cutout strength 0 is identity',
    diffCount(
          frame,
          applyBodyCutoutEffect(
            frame,
            maskA,
            BodyCutoutEffect.silhouette,
            0,
          ),
        ) ==
        0,
  );
  var mismatchThrew = false;
  try {
    applyBodyCutoutEffect(
      syntheticMovingSubjectFrame(width: 80, height: 60),
      maskA,
      BodyCutoutEffect.silhouette,
      1,
    );
  } on ArgumentError {
    mismatchThrew = true;
  }
  check('cutout mask size mismatch throws', mismatchThrew);

  // --- Body reshape warp pixel proof -----------------------
  final cx = syntheticSubjectCentreX(0.5);
  final faceBox = (
    left: cx - 0.055,
    top: 0.115,
    right: cx + 0.055,
    bottom: 0.285,
  );
  int tealRun(RgbaImage img, int y) {
    var n = 0;
    for (var x = 0; x < img.width; x++) {
      final o = (y * img.width + x) * 4;
      if (img.pixels[o] < 80 &&
          img.pixels[o + 1] > 90 &&
          img.pixels[o + 2] > 90) {
        n++;
      }
    }
    return n;
  }

  final slimSettings = BeautySettings(
    strengths: const {
      BeautyParameter.bodySlim: 80,
      BeautyParameter.waistReshape: 80,
    },
  );
  final slim = applyBodyReshape(
    frame,
    slimSettings,
    faceBox: faceBox,
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
  );
  check('reshape applied', slim.applied);
  check(
    'waist narrows (${tealRun(frame, 58)} -> ${tealRun(slim.image, 58)})',
    tealRun(slim.image, 58) < tealRun(frame, 58) - 3,
  );
  check(
    'far background corner untouched',
    slim.image.pixels[bo] == frame.pixels[bo] &&
        slim.image.pixels[bo + 1] == frame.pixels[bo + 1],
  );
  var alphaKept = true;
  for (var i = 3; i < frame.pixels.length; i += 4) {
    if (frame.pixels[i] != slim.image.pixels[i]) alphaKept = false;
  }
  check('reshape keeps alpha', alphaKept);
  check(
    'reshape labelled approximation',
    slim.notes.any((n) => n.contains('no body model')),
  );

  // Each body parameter renders (changes pixels) on its own.
  for (final param in BeautyParameter.inCategory(
    BeautyCategory.bodyReshape,
  )) {
    final r = applyBodyReshape(
      frame,
      BeautySettings(strengths: {param: 90}),
      faceBox: faceBox,
      backgroundFrames: background,
      previousFrame: syntheticMovingSubjectFrame(t: 0.38),
    );
    check(
      '${param.name} renders',
      r.applied && diffCount(frame, r.image) > 0,
    );
  }

  // Refusals are labelled and pixel-identical.
  final noRef = applyBodyReshape(frame, slimSettings);
  check('no face + no reference refused', !noRef.applied);
  check('refusal unchanged', diffCount(frame, noRef.image) == 0);
  check(
    'refusal labelled',
    noRef.notes.any((n) => n.contains('not rendered')),
  );
  final blankReshape = applyBodyReshape(blank, slimSettings, faceBox: faceBox);
  check('blank frame reshape refused', !blankReshape.applied);
  check('blank refusal unchanged', diffCount(blank, blankReshape.image) == 0);

  // --- Shared frame path (preview = photo = export) --------
  final face = convertMediaPipeFace(
    syntheticMediaPipeFace(cx: 0.5, cy: 0.2, rx: 0.055, ry: 0.085),
  ).face;
  final applied = applyBeautyToFrame(
    frame,
    slimSettings,
    faces: [face],
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
  );
  check('shared path body applied', applied.bodyReshapeApplied);
  check(
    'shared path confidence reported',
    (applied.bodySegmentationConfidence ?? 0) > 0.8,
  );
  check('shared path changes pixels', diffCount(frame, applied.image) > 0);
  final again = applyBeautyToFrame(
    frame,
    slimSettings,
    faces: [face],
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
  );
  check(
    'shared path deterministic (preview=export)',
    diffCount(applied.image, again.image) == 0,
  );

  final faceOnly = applyBeautyToFrame(frame, slimSettings, faces: [face]);
  check(
      'photo path (face seed only) body applied', faceOnly.bodyReshapeApplied);

  final noFaceBg = applyBeautyToFrame(
    frame,
    slimSettings,
    faces: const [],
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
  );
  check('no-face + background body applied', noFaceBg.bodyReshapeApplied);
  check(
    'no-face body labelled silhouette proportions',
    noFaceBg.notes.any((n) => n.contains('silhouette only')),
  );

  final noFaceNoRef = applyBeautyToFrame(frame, slimSettings, faces: const []);
  check('no-face no-reference body refused', !noFaceNoRef.bodyReshapeApplied);
  check(
    'no-face no-reference unchanged',
    diffCount(frame, noFaceNoRef.image) == 0,
  );

  final unavailableBg = applyBeautyToFrame(
    frame,
    slimSettings,
    faces: const [],
    detectorUnavailableReason: 'test floor',
    backgroundFrames: background,
    previousFrame: syntheticMovingSubjectFrame(t: 0.38),
  );
  check(
    'detector unavailable + background body applied',
    unavailableBg.bodyReshapeApplied,
  );
  final unavailableNoRef = applyBeautyToFrame(
    frame,
    slimSettings,
    faces: const [],
    detectorUnavailableReason: 'test floor',
  );
  check(
    'detector unavailable no-reference body refused',
    !unavailableNoRef.bodyReshapeApplied,
  );

  // Lighting scaling includes body category.
  final scaled = scaleBeautySettingsForLighting(slimSettings, 0.5);
  check(
    'lighting scale reduces body strength',
    scaled.strengthOf(BeautyParameter.bodySlim) == 40,
  );

  // --- FPS stats depth --------------------------------------
  final stats = beautyFpsStats([
    for (var i = 0; i < 19; i++) const Duration(milliseconds: 10),
    const Duration(milliseconds: 50),
  ]);
  check('fps p99 captures tail', stats.p99Ms == 50);
  check('fps max/min', stats.maxMs == 50 && stats.minMs == 10);
  check('fps over-budget count', stats.overBudget30 == 1);
  check('fps json carries tail', stats.toJson()['overBudget30'] == 1);

  stdout.writeln(
    'slice I tests: $_passed passed, $_failed failed '
    '(synthetic fixture only; real face/footage/device NOT RUN)',
  );
  if (_failed > 0) exit(1);
}
