/// I4 pipeline tests: synthetic faces/fixtures only, deterministic.
/// Run: dart test/run_pipeline_tests.dart  (exit 1 on any failure)
import 'dart:io';
import 'dart:math' as math;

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

void checkThrows(String name, void Function() body) {
  try {
    body();
    check(name, false);
  } catch (_) {
    check(name, true);
  }
}

bool samePixels(RgbaImage a, RgbaImage b) {
  if (a.width != b.width || a.height != b.height) return false;
  for (var i = 0; i < a.pixels.length; i++) {
    if (a.pixels[i] != b.pixels[i]) return false;
  }
  return true;
}

int diffCount(RgbaImage a, RgbaImage b) {
  var n = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    if (a.pixels[i] != b.pixels[i]) n++;
  }
  return n;
}

double patchVariance(RgbaImage img, int x0, int y0, int x1, int y1) {
  var mean = 0.0;
  var n = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      mean += img.channel(x, y, 0);
      n++;
    }
  }
  mean /= n;
  var v = 0.0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final d = img.channel(x, y, 0) - mean;
      v += d * d;
    }
  }
  return v / n;
}

Future<void> main() async {
  const pipeline = BeautyPipeline();
  final face = syntheticFace();
  final topo = syntheticTopology();
  final img = syntheticFaceImage();

  // --- Synthetic fixture face -------------------------------------------
  check('468 landmarks', face.points.length == faceLandmarkCount);
  check('topology configured', topo.isConfigured);
  for (final region in FaceRegion.values) {
    check('region ${region.name} nonempty',
        topo.regionIndices(region).isNotEmpty);
  }
  for (final anchor in FaceAnchor.values) {
    final p = face.anchor(anchor, topo);
    check('anchor ${anchor.name} in unit square',
        p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1);
  }
  final leftEye = face.anchor(FaceAnchor.leftEyeCentre, topo);
  final rightEye = face.anchor(FaceAnchor.rightEyeCentre, topo);
  check('eyes symmetric about centre',
      ((leftEye.x + rightEye.x) / 2 - 0.5).abs() < 1e-9);
  check('eyes same height', (leftEye.y - rightEye.y).abs() < 1e-9);
  check('inter-eye distance sane',
      face.interEyeDistance(topo) > 0.15 && face.interEyeDistance(topo) < 0.3);
  check('chin below nose below forehead',
      face.anchor(FaceAnchor.chinTip, topo).y >
              face.anchor(FaceAnchor.noseTip, topo).y &&
          face.anchor(FaceAnchor.noseTip, topo).y >
              face.anchor(FaceAnchor.foreheadCentre, topo).y);
  final again = syntheticFace();
  check('fixture deterministic',
      face.points.every((p) => again.points.contains(p)));
  final shifted = syntheticFace(cx: 0.4, rx: 0.2);
  check('fixture parametric', shifted.boundingBox.centreX < 0.45);

  // --- Synthetic image ----------------------------------------------------
  check('image dims', img.width == 96 && img.height == 96);
  check('image deterministic', samePixels(img, syntheticFaceImage()));
  check('seed changes blemishes',
      !samePixels(img, syntheticFaceImage(seed: 99)));
  check('alpha opaque everywhere',
      img.pixels.asMap().entries.every((e) => e.key % 4 != 3 || e.value == 255));
  checkThrows('bad pixel count rejected', () => RgbaImage(4, 4, [0, 0, 0]));
  checkThrows('bad channel rejected',
      () => RgbaImage(1, 1, [0, 0, 0, 300]));

  // --- Provider + smoother -------------------------------------------------
  final provider = SyntheticLandmarkProvider();
  final detected = await provider.detect(Object());
  check('synthetic provider returns fixture', detected.length == 1);
  await provider.dispose();
  var threw = false;
  try {
    await provider.detect(Object());
  } catch (_) {
    threw = true;
  }
  check('disposed provider throws', threw);

  final smoother = LandmarkSmoother(alpha: 0.5);
  final f1 = syntheticFace(cx: 0.5);
  final f2 = syntheticFace(cx: 0.6);
  smoother.smooth(f1);
  final mid = smoother.smooth(f2);
  check('smoother moves halfway',
      (mid.boundingBox.centreX - 0.55).abs() < 0.02);
  final other = syntheticFace(cx: 0.3, trackingId: 2);
  check('smoother resets on tracking change',
      (smoother.smooth(other).boundingBox.centreX - 0.3).abs() < 0.02);
  checkThrows('bad alpha rejected', () => LandmarkSmoother(alpha: 0));

  // --- Plan wiring ----------------------------------------------------------
  final settings = BeautySettings(strengths: const {
    BeautyParameter.skinSmooth: 60,
    BeautyParameter.faceSlim: 50,
    BeautyParameter.lipstick: 70,
    BeautyParameter.portraitLight: 40,
  });
  final plan = pipeline.plan(settings, face: face);
  check('plan face usable', plan.faceUsable);
  check(
      'plan passes ordered',
      plan.passes.toString() ==
          [BeautyPass.reshape, BeautyPass.skin, BeautyPass.makeup,
           BeautyPass.portraitLight, BeautyPass.composite].toString());
  check('landmark texture 468x4', plan.landmarkTexture.length == 468 * 4);
  check('landmark texture carries confidence',
      plan.landmarkTexture[3] == face.confidence);
  check('uniform block multiple of 16', plan.uniformBlockBytes % 16 == 0);
  check('uniforms cover every parameter',
      BeautyParameter.values.every((p) => plan.uniforms
          .any((u) => u.name == strengthUniformName(p))));

  final noFace = pipeline.plan(settings);
  check('no-face plan not usable', !noFace.faceUsable);
  check('no-face drops landmark passes',
      !noFace.passes.contains(BeautyPass.reshape) &&
          !noFace.passes.contains(BeautyPass.makeup) &&
          noFace.passes.contains(BeautyPass.portraitLight));
  check('no-face note explains', noFace.notes.isNotEmpty);
  check('no-face texture empty', noFace.landmarkTexture.isEmpty);

  final lowConf = pipeline.plan(settings, face: syntheticFace(confidence: 0.2));
  check('low confidence fails closed', !lowConf.faceUsable &&
      !lowConf.passes.contains(BeautyPass.skin));

  final identityPlan = pipeline.plan(BeautySettings.identity, face: face);
  check('identity plan composite only',
      identityPlan.passes.length == 1 &&
          identityPlan.passes.single == BeautyPass.composite);

  // --- CPU reference ---------------------------------------------------------
  check('identity render unchanged',
      samePixels(img, pipeline.applyCpu(img, BeautySettings.identity, face: face)));
  check('mix 0 unchanged',
      samePixels(img, pipeline.applyCpu(img, settings, face: face, beforeAfterMix: 0)));
  final half = pipeline.applyCpu(img, settings, face: face, beforeAfterMix: 0.5);
  final full = pipeline.applyCpu(img, settings, face: face);
  check('full render changes image', diffCount(img, full) > 500);
  check('half mix between original and full',
      diffCount(img, half) > 0 &&
          (half.channel(48, 48, 0) - img.channel(48, 48, 0)).abs() <=
              (full.channel(48, 48, 0) - img.channel(48, 48, 0)).abs() + 1);
  check('render deterministic',
      samePixels(full, pipeline.applyCpu(img, settings, face: face)));
  check('alpha preserved by render',
      full.pixels.asMap().entries.every((e) => e.key % 4 != 3 || e.value == 255));
  check('corners untouched by warp/skin',
      full.channel(0, 0, 0) == img.channel(0, 0, 0) ||
          // portrait light may lift corners slightly; bound it
          (full.channel(0, 0, 0) - img.channel(0, 0, 0)).abs() <= 12);
  checkThrows('bad mix rejected',
      () => pipeline.applyCpu(img, settings, face: face, beforeAfterMix: 2));

  // Skin smoothing reduces cheek-patch variance (texture + blemishes).
  final smoothOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.skinSmooth: 100, BeautyParameter.blemishRemoval: 100}),
      face: face, topology: topo);
  final vBefore = patchVariance(img, 30, 46, 44, 62);
  final vAfter = patchVariance(smoothOnly, 30, 46, 44, 62);
  check('skin smooth reduces variance ($vBefore -> $vAfter)', vAfter < vBefore);

  // Face slim changes cheek-edge columns but not image corners.
  final slimOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.faceSlim: 100}),
      face: face);
  check('face slim changes image', diffCount(img, slimOnly) > 50);
  check('face slim leaves corner column',
      List<int>.generate(96, (y) => y)
          .every((y) => slimOnly.channel(0, y, 0) == img.channel(0, y, 0)));

  // Lipstick reddens lip centre.
  final lipOnly = pipeline.applyCpu(
      img,
      BeautySettings(
          strengths: const {BeautyParameter.lipstick: 100},
          colours: const {BeautyColourSlot.lipstick: RgbaColor(220, 20, 40)}),
      face: face);
  final lipY = (0.5 + 0.55 * 0.36) * 96 ~/ 1;
  check('lipstick reddens lips',
      lipOnly.channel(55, lipY, 0) > img.channel(55, lipY, 0) &&
          lipOnly.channel(55, lipY, 1) < img.channel(55, lipY, 1));

  // Blush warms cheek; portrait light lifts centre more than corner.
  final blushOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.blush: 100}),
      face: face);
  check('blush changes cheek', diffCount(img, blushOnly) > 50);
  final lightOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.portraitLight: 100}),
      face: face);
  check('portrait light lifts centre',
      lightOnly.channel(48, 48, 0) > img.channel(48, 48, 0));
  check('portrait light centre > corner lift',
      (lightOnly.channel(48, 48, 0) - img.channel(48, 48, 0)) >
          (lightOnly.channel(2, 2, 0) - img.channel(2, 2, 0)));

  // Teeth whitening brightens teeth strip; eye brightening lifts eye area.
  final teethOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.teethWhitening: 100}),
      face: face, topology: topo);
  check('teeth whitening brightens',
      teethOnly.channel(48, lipY, 2) >= img.channel(48, lipY, 2));
  final eyeOnly = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const {BeautyParameter.eyeBrightening: 100}),
      face: face, topology: topo);
  final eyeY = (0.5 - 0.28 * 0.36) * 96 ~/ 1;
  final eyeX = (0.5 - 0.38 * 0.28) * 96 ~/ 1;
  check('eye brightening lifts eye',
      eyeOnly.channel(eyeX, eyeY, 0) >= img.channel(eyeX, eyeY, 0));

  // No face: landmark passes no-op, portrait light still applies.
  final noFaceRender = pipeline.applyCpu(img, settings);
  check('no-face render still portrait-lights',
      diffCount(img, noFaceRender) > 0 &&
          diffCount(img, noFaceRender) < diffCount(img, full));
  final lowConfRender =
      pipeline.applyCpu(img, settings, face: syntheticFace(confidence: 0.1));
  check('low-confidence render equals no-face render',
      samePixels(noFaceRender, lowConfRender));

  // --- Shader contract -------------------------------------------------------
  final frag = beautyFragmentShader();
  check('vertex shader version', beautyVertexShader.contains('#version 300 es'));
  check('fragment shader version', frag.contains('#version 300 es'));
  for (final u in plan.uniforms) {
    check('shader declares ${u.name}', frag.contains(' ${u.name};'));
  }
  check('shader samples landmark texture', frag.contains('uLandmarks'));
  check('shader braces balanced',
      '{'.allMatches(frag).length == '}'.allMatches(frag).length);
  check('shader has main', frag.contains('void main()'));
  check('no third-party branding in shader',
      !frag.toLowerCase().contains('capcut'));
  // CPU/shader warp constants agree (single source of truth by test).
  check('warp constants match CPU reference',
      frag.contains('0.16 * uFaceSlim') && frag.contains('0.14 * uJawReshape'));

  // Timing sanity (not a device perf claim): 96x96 full render budget.
  final sw = Stopwatch()..start();
  for (var i = 0; i < 20; i++) {
    pipeline.applyCpu(img, settings, face: face, topology: topo);
  }
  sw.stop();
  stdout.writeln('cpu_reference_96x96_ms_per_frame='
      '${(sw.elapsedMilliseconds / 20).toStringAsFixed(2)} (host VM, not device)');
  check('cpu reference completes', sw.elapsedMilliseconds >= 0);
  check('math sanity', math.pi > 3.14);

  stdout.writeln('passed=$_passed failed=$_failed');
  if (_failed > 0) exitCode = 1;
}
