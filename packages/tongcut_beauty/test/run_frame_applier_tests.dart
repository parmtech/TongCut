/// Slice 18 frame-applier tests: synthetic 478-point fixture only.
/// No model inference, no real face, no device. Run:
///   dart test/run_frame_applier_tests.dart  (exit 1 on failure)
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

void main() {
  final image = syntheticFaceImage(width: 96, height: 96);
  final face = convertMediaPipeFace(syntheticMediaPipeFace()).face;
  final settings = BeautySettings(
    strengths: const {
      BeautyParameter.skinSmooth: 80,
      BeautyParameter.faceSlim: 60,
      BeautyParameter.lipstick: 80,
      BeautyParameter.portraitLight: 50,
    },
    colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
  );

  // Applied to a detected face: pixels change, alpha kept.
  final applied = applyBeautyToFrame(image, settings, faces: [face]);
  check('applied outcome', applied.landmarkPassesApplied);
  check('applied faces counted', applied.facesApplied == 1);
  check('applied changes pixels', diffCount(image, applied.image) > 0);
  var alphaKept = true;
  for (var i = 3; i < image.pixels.length; i += 4) {
    if (image.pixels[i] != applied.image.pixels[i]) alphaKept = false;
  }
  check('applied keeps alpha', alphaKept);

  // Preview/export parity: same inputs, byte-identical output.
  final again = applyBeautyToFrame(image, settings, faces: [face]);
  check('parity deterministic', diffCount(applied.image, again.image) == 0);

  // Identity: unchanged, labelled.
  final identity = applyBeautyToFrame(
    image,
    BeautySettings.identity,
    faces: [face],
  );
  check(
    'identity outcome',
    identity.outcome == BeautyApplyOutcome.identity,
  );
  check('identity unchanged', diffCount(image, identity.image) == 0);

  // No face: landmark passes skipped + labelled; portrait light
  // is frame-wide so pixels may change, but a landmark-only
  // setting must be a strict no-op.
  final landmarkOnly = BeautySettings(
    strengths: const {BeautyParameter.faceSlim: 90},
  );
  final noFace = applyBeautyToFrame(image, landmarkOnly, faces: const []);
  check('no-face outcome', noFace.outcome == BeautyApplyOutcome.noUsableFace);
  check('no-face labelled', noFace.notes.any((n) => n.contains('No face')));
  check('no-face no distortion', diffCount(image, noFace.image) == 0);

  // Low confidence fails closed the same way.
  final lowFace = convertMediaPipeFace(
    syntheticMediaPipeFace(confidence: 0.2),
  ).face;
  final low = applyBeautyToFrame(image, landmarkOnly, faces: [lowFace]);
  check(
      'low-confidence outcome', low.outcome == BeautyApplyOutcome.noUsableFace);
  check('low-confidence no distortion', diffCount(image, low.image) == 0);

  // Detector unavailable: labelled saved-not-applied.
  final unavailable = applyBeautyToFrame(
    image,
    landmarkOnly,
    faces: const [],
    detectorUnavailableReason: 'test floor',
  );
  check(
    'unavailable outcome',
    unavailable.outcome == BeautyApplyOutcome.detectorUnavailable,
  );
  check(
    'unavailable labelled',
    unavailable.notes.any((n) => n.contains('not applied')),
  );
  check(
    'unavailable no distortion',
    diffCount(image, unavailable.image) == 0,
  );

  // Multi-face: both applied, portrait light once (deterministic
  // and different from single-face result).
  final face2 = convertMediaPipeFace(
    syntheticMediaPipeFace(cx: 0.3, trackingId: 2),
  ).face;
  final multi = applyBeautyToFrame(image, settings, faces: [face, face2]);
  check('multi-face counted', multi.facesApplied == 2);
  check('multi-face changes pixels', diffCount(image, multi.image) > 0);

  // Slice I: body reshape renders via classic segmentation
  // (face-seeded) or refuses labelled — never faked, and
  // the old not-rendered note is gone. Full pixel proof on
  // the moving-subject fixture: run_slice_i_tests.dart.
  final body = applyBeautyToFrame(
    image,
    BeautySettings(strengths: const {BeautyParameter.bodySlim: 50}),
    faces: [face],
  );
  check(
    'body rendered or labelled refusal',
    body.bodyReshapeApplied ||
        body.notes.any((n) => n.contains('not rendered')),
  );
  check(
    'body approximation labelled',
    body.notes.any((n) => n.contains('no body model')) ||
        body.notes.any((n) => n.contains('not rendered')),
  );

  // Approved gate + bundled record + platform floors.
  check('record bundled', mediaPipeFaceLandmarkerRecord.bundled);
  check('approved gate ready', approvedBeautyGate().ready);
  check(
    'default gate still fail-closed',
    !evaluateLandmarkModelGate().ready,
  );
  check(
    'android 27 gated',
    !beautyPlatformEligibility(
      platform: BeautyPlatform.android,
      androidApiLevel: 27,
    ).eligible,
  );
  check(
    'android 28 eligible',
    beautyPlatformEligibility(
      platform: BeautyPlatform.android,
      androidApiLevel: 28,
    ).eligible,
  );
  check(
    'intel mac gated',
    !beautyPlatformEligibility(
      platform: BeautyPlatform.macos,
      macosMajorVersion: 14,
      macosAppleSilicon: false,
    ).eligible,
  );
  check(
    'macos 13 gated',
    !beautyPlatformEligibility(
      platform: BeautyPlatform.macos,
      macosMajorVersion: 13,
      macosAppleSilicon: true,
    ).eligible,
  );
  check(
    'linux eligible',
    beautyPlatformEligibility(platform: BeautyPlatform.linux).eligible,
  );
  check(
    'windows eligible',
    beautyPlatformEligibility(platform: BeautyPlatform.windows).eligible,
  );
  check(
    'metrics disclosure present',
    mediaPipeMetricsDisclosure.contains('never uploaded') &&
        mediaPipeMetricsDisclosure.contains('metrics'),
  );

  stdout.writeln('frame_applier: $_passed passed, $_failed failed');
  if (_failed > 0) exit(1);
}
