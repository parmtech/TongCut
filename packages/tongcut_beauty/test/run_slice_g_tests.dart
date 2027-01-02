/// Slice G beauty accuracy tests: anchor-geometry gate,
/// low-light adaptive strength, temporal smoothing.
/// Synthetic fixtures only; no model inference, no real face,
/// no device. Run: dart test/run_slice_g_tests.dart
/// (exit 1 on any failure)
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

FaceLandmarkSet mpFace({
  double cx = 0.5,
  double cy = 0.5,
  double rx = 0.28,
  double ry = 0.36,
  double confidence = 0.99,
}) =>
    convertMediaPipeFace(
      syntheticMediaPipeFace(
        cx: cx,
        cy: cy,
        rx: rx,
        ry: ry,
        confidence: confidence,
      ),
    ).face;

/// Same face with two anchor points swapped (mirrored eyes).
FaceLandmarkSet mirroredEyes(FaceLandmarkSet face) {
  final pts = List<LandmarkPoint>.of(face.points);
  final tmp = pts[159];
  pts[159] = pts[386];
  pts[386] = tmp;
  return FaceLandmarkSet(points: pts, confidence: face.confidence);
}

void main() {
  final topo = mediaPipeTopology();
  final face = mpFace();

  // --- Geometry plausibility ---------------------------------
  check(
    'synthetic MediaPipe face plausible',
    beautyFaceGeometryProblem(face, topo) == null,
  );
  check(
    'profile-ish narrow face plausible',
    beautyFaceGeometryProblem(mpFace(rx: 0.14), topo) == null,
  );
  check(
    'mirrored eyes rejected',
    beautyFaceGeometryProblem(mirroredEyes(face), topo) != null,
  );
  final collapsed = FaceLandmarkSet(
    points: List<LandmarkPoint>.filled(
      faceLandmarkCount,
      const LandmarkPoint(0.5, 0.5),
    ),
    confidence: 0.99,
  );
  check(
    'collapsed mesh rejected',
    beautyFaceGeometryProblem(collapsed, topo) != null,
  );
  // Selection with topology drops the mirrored face, keeps good.
  final sel = selectBeautyFaces(
    [mirroredEyes(face), mpFace(cx: 0.3, rx: 0.18)],
    topology: topo,
  );
  check('geometry selection keeps 1', sel.selected.length == 1);
  check('geometry skip counted invalid', sel.skippedInvalid == 1);
  // Without topology, selection behaviour is unchanged.
  check(
    'topology-free selection unchanged',
    selectBeautyFaces([mirroredEyes(face)]).selected.length == 1,
  );

  // --- Low-light adaptive strength ---------------------------
  final settings = BeautySettings(
    strengths: const {
      BeautyParameter.skinSmooth: 80,
      BeautyParameter.faceSlim: 60,
      BeautyParameter.lipstick: 80,
      BeautyParameter.portraitLight: 50,
    },
    colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
  );
  final image = syntheticFaceImage(width: 96, height: 96);
  final normal = applyBeautyToFrame(image, settings, faces: [face]);
  check('normal light scale 1', normal.strengthScale == 1.0);
  check('normal light applied', normal.facesApplied == 1);

  final dark = RgbaImage(96, 96, [
    for (var i = 0; i < image.pixels.length; i++)
      i % 4 == 3 ? 255 : (image.pixels[i] * 0.16).round(),
  ]);
  final low = applyBeautyToFrame(dark, settings, faces: [face]);
  check('low-light classified', low.lighting == BeautyFrameLighting.lowLight);
  check(
    'low-light scale reduced',
    low.strengthScale >= 0.45 && low.strengthScale < 0.85,
  );
  check('low-light still applied', low.facesApplied == 1);
  check(
    'low-light reduction labelled',
    low.notes.any((n) => n.contains('strength reduced')),
  );
  check('low-light changes pixels', diffCount(dark, low.image) > 0);
  // Deterministic: same inputs, byte-identical output.
  final lowAgain = applyBeautyToFrame(dark, settings, faces: [face]);
  check('low-light deterministic', diffCount(low.image, lowAgain.image) == 0);

  // Scaling touches makeup/reshape/hair only.
  final scaled = scaleBeautySettingsForLighting(settings, 0.5);
  check(
    'skin strength unscaled',
    scaled.strengthOf(BeautyParameter.skinSmooth) == 80,
  );
  check(
    'portrait light unscaled',
    scaled.strengthOf(BeautyParameter.portraitLight) == 50,
  );
  check('lipstick halved', scaled.strengthOf(BeautyParameter.lipstick) == 40);
  check('face slim halved', scaled.strengthOf(BeautyParameter.faceSlim) == 30);
  check(
    'scale 1 identity',
    identical(scaleBeautySettingsForLighting(settings, 1), settings),
  );

  // Overexposed: flat 0.70.
  final blown = RgbaImage(96, 96, List<int>.filled(96 * 96 * 4, 252));
  final over = applyBeautyToFrame(blown, settings, faces: [face]);
  check(
    'overexposed classified',
    over.lighting == BeautyFrameLighting.overexposed,
  );
  check('overexposed scale 0.70', over.strengthScale == 0.70);

  // Lighting judged on largest selected face: a tiny dark
  // background face listed first must not label the lit
  // subject low-light. Subject face box is lit in `image`.
  final tinyDark = mpFace(cx: 0.08, cy: 0.08, rx: 0.05, ry: 0.06);
  final judged = applyBeautyToFrame(
    image,
    settings,
    faces: [tinyDark, face],
  );
  check(
    'lighting judged on largest face',
    judged.lighting == BeautyFrameLighting.normal,
  );

  // --- Temporal smoothing ------------------------------------
  final smoother = BeautyTemporalSmoother(alpha: 0.5);
  final f1 = mpFace(cx: 0.50);
  final f2 = mpFace(cx: 0.54);
  final s1 = smoother.smooth([f1]);
  check('first frame unsmoothed', identical(s1.single, f1));
  final s2 = smoother.smooth([f2]);
  final nose1 = f1.anchor(FaceAnchor.noseTip, topo).x;
  final nose2 = f2.anchor(FaceAnchor.noseTip, topo).x;
  final noseS = s2.single.anchor(FaceAnchor.noseTip, topo).x;
  check(
    'second frame EMA between',
    noseS > nose1 && noseS < nose2,
  );
  check(
    'EMA midpoint at alpha 0.5',
    (noseS - (nose1 + nose2) / 2).abs() < 1e-9,
  );
  // Scene cut: centre jumps far, passes through raw.
  final cut = mpFace(cx: 0.12, rx: 0.10);
  final s3 = smoother.smooth([cut]);
  check('scene cut unsmoothed', identical(s3.single, cut));
  // Empty frame resets history.
  check('empty frame passes', smoother.smooth(const []).isEmpty);
  final s4 = smoother.smooth([f2]);
  check('after empty unsmoothed', identical(s4.single, f2));
  // Multi-face matching by centre, order preserved.
  final multi = BeautyTemporalSmoother(alpha: 0.5);
  final a1 = mpFace(cx: 0.30, rx: 0.15);
  final b1 = mpFace(cx: 0.72, rx: 0.15);
  multi.smooth([a1, b1]);
  final a2 = mpFace(cx: 0.32, rx: 0.15);
  final b2 = mpFace(cx: 0.70, rx: 0.15);
  final ms = multi.smooth([b2, a2]); // swapped listing order
  final msNose0 = ms[0].anchor(FaceAnchor.noseTip, topo).x;
  final bNose = (b1.anchor(FaceAnchor.noseTip, topo).x +
          b2.anchor(FaceAnchor.noseTip, topo).x) /
      2;
  check(
    'multi-face matched by centre not order',
    (msNose0 - bNose).abs() < 1e-9,
  );
  var threw = false;
  try {
    BeautyTemporalSmoother(alpha: 0);
  } on ArgumentError {
    threw = true;
  }
  check('bad alpha rejected', threw);

  stdout.writeln('slice_g_beauty: $_passed passed, $_failed failed');
  if (_failed > 0) exit(1);
}
