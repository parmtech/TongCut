/// L3 landmark adapter tests: synthetic 478-point fixture only.
/// No model, no real face, no device. Run:
///   dart test/run_landmark_adapter_tests.dart  (exit 1 on failure)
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

void checkThrows(String name, void Function() body) {
  try {
    body();
    check(name, false);
  } catch (_) {
    check(name, true);
  }
}

int diffCount(RgbaImage a, RgbaImage b) {
  var n = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    if (a.pixels[i] != b.pixels[i]) n++;
  }
  return n;
}

Future<void> main() async {
  // --- Licence record + gate (fail closed by default) ----------------------
  check('record permissive code+weights',
      mediaPipeFaceLandmarkerRecord.permissiveCodeAndWeights);
  check('record bundled (slice 18)', mediaPipeFaceLandmarkerRecord.bundled);
  check('record on-device only', mediaPipeFaceLandmarkerRecord.onDeviceOnly);
  check('record hash is sha256 hex',
      mediaPipeFaceLandmarkerRecord.expectedSha256.length == 64);
  final gate = evaluateLandmarkModelGate();
  check('default gate blocked', !gate.ready);
  check('default gate lists 5 blockers', gate.blockers.length == 5);
  check(
      'partial approval still blocked',
      !evaluateLandmarkModelGate(
              ownerApprovedBundling: true, modelBundled: true)
          .ready);
  check(
      'all conditions ready',
      evaluateLandmarkModelGate(
        ownerApprovedBundling: true,
        modelBundled: true,
        sha256VerifiedAgainstRecord: true,
        noticesShippedInApp: true,
        platformFloorAccepted: true,
      ).ready);

  // --- Topology -------------------------------------------------------------
  final topo = mediaPipeTopology();
  check('topology configured', topo.isConfigured);
  for (final region in FaceRegion.values) {
    final idx = topo.regionIndices(region);
    check('region ${region.name} nonempty in-range',
        idx.isNotEmpty && idx.every((i) => i >= 0 && i < 468));
  }
  for (final anchor in FaceAnchor.values) {
    final i = topo.anchorIndex(anchor);
    check('anchor ${anchor.name} in-range', i >= 0 && i < 468);
  }
  check('chin anchor is 152', topo.anchorIndex(FaceAnchor.chinTip) == 152);
  check(
      'mouth corners 61/291',
      topo.anchorIndex(FaceAnchor.leftMouthCorner) == 61 &&
          topo.anchorIndex(FaceAnchor.rightMouthCorner) == 291);

  // --- Raw validation ---------------------------------------------------------
  final raw = syntheticMediaPipeFace();
  check('synthetic raw has 478 points',
      raw.points.length == mediaPipeLandmarkCount);
  checkThrows(
      '467 points rejected',
      () => RawMediaPipeFace(
          points: raw.points.sublist(0, 467), confidence: 0.9));
  checkThrows(
      '468 points rejected (iris required)',
      () => RawMediaPipeFace(
          points: raw.points.sublist(0, 468), confidence: 0.9));
  checkThrows('confidence >1 rejected',
      () => RawMediaPipeFace(points: raw.points, confidence: 1.5));
  checkThrows('NaN confidence rejected',
      () => RawMediaPipeFace(points: raw.points, confidence: double.nan));
  final nanPts = List<LandmarkPoint>.of(raw.points);
  nanPts[10] = const LandmarkPoint(double.nan, 0.5);
  checkThrows('NaN landmark rejected',
      () => RawMediaPipeFace(points: nanPts, confidence: 0.9));
  final farPts = List<LandmarkPoint>.of(raw.points);
  farPts[10] = const LandmarkPoint(3.0, 0.5);
  checkThrows('grossly out-of-frame landmark rejected',
      () => RawMediaPipeFace(points: farPts, confidence: 0.9));
  final edgePts = List<LandmarkPoint>.of(raw.points);
  edgePts[10] = const LandmarkPoint(-0.05, 1.02);
  check('slightly out-of-frame tolerated',
      RawMediaPipeFace(points: edgePts, confidence: 0.9).points.length == 478);

  // --- Conversion -------------------------------------------------------------
  final conv = convertMediaPipeFace(raw);
  check('converted face has 468 points',
      conv.face.points.length == faceLandmarkCount);
  check(
      'mesh order preserved',
      conv.face.points[152] == raw.points[152] &&
          conv.face.points[61] == raw.points[61]);
  check(
      'iris centres retained',
      conv.leftIrisCentre == raw.points[468] &&
          conv.rightIrisCentre == raw.points[473]);
  check('confidence + tracking carried',
      conv.face.confidence == 0.99 && conv.face.trackingId == 1);
  final face = conv.face;
  check(
      'eyes image-left/right ordered',
      face.anchor(FaceAnchor.leftEyeCentre, topo).x <
          face.anchor(FaceAnchor.rightEyeCentre, topo).x);
  check(
      'chin below nose below forehead',
      face.anchor(FaceAnchor.chinTip, topo).y >
              face.anchor(FaceAnchor.noseTip, topo).y &&
          face.anchor(FaceAnchor.noseTip, topo).y >
              face.anchor(FaceAnchor.foreheadCentre, topo).y);
  check('inter-eye distance sane',
      face.interEyeDistance(topo) > 0.15 && face.interEyeDistance(topo) < 0.3);
  check(
      'bbox inside unit square',
      face.boundingBox.left >= 0 &&
          face.boundingBox.right <= 1 &&
          face.boundingBox.top >= 0 &&
          face.boundingBox.bottom <= 1);

  // --- Provider: blocked by default, works with injected detector ------------
  var detectorCalls = 0;
  Future<List<RawMediaPipeFace>> fakeDetector(Object frameRef) async {
    detectorCalls++;
    return <RawMediaPipeFace>[syntheticMediaPipeFace()];
  }

  final blocked = MediaPipeLandmarkProvider(detector: fakeDetector);
  var threw = false;
  try {
    await blocked.detect(Object());
  } on StateError catch (e) {
    threw = e.message.contains('owner approval');
  }
  check('blocked provider throws with reason', threw);
  check('blocked provider never calls detector', detectorCalls == 0);

  final ready = MediaPipeLandmarkProvider(
    detector: fakeDetector,
    gate: const LandmarkModelGate(<String>[]),
  );
  final detected = await ready.detect(Object());
  check('ready provider converts injected raw output',
      detected.length == 1 && detected.single.points.length == 468);
  check('provider topology is mediapipe topology',
      ready.topology.anchorIndex(FaceAnchor.chinTip) == 152);
  await ready.dispose();
  threw = false;
  try {
    await ready.detect(Object());
  } catch (_) {
    threw = true;
  }
  check('disposed provider throws', threw);

  // --- End to end: raw 478 -> topology -> CPU retouch/reshape/makeup --------
  const pipeline = BeautyPipeline();
  final img = syntheticFaceImage();
  final settings = BeautySettings(
    strengths: const <BeautyParameter, int>{
      BeautyParameter.skinSmooth: 80,
      BeautyParameter.faceSlim: 60,
      BeautyParameter.jawReshape: 50,
      BeautyParameter.lipstick: 80,
      BeautyParameter.blush: 60,
    },
    colours: const <BeautyColourSlot, RgbaColor>{
      BeautyColourSlot.lipstick: RgbaColor(220, 20, 40),
    },
  );
  final plan = pipeline.plan(settings, face: face);
  check('plan usable with converted face', plan.faceUsable);
  check('plan landmark texture 468x4', plan.landmarkTexture.length == 468 * 4);
  final out = pipeline.applyCpu(img, settings, face: face, topology: topo);
  check('retouch/reshape/makeup changes image', diffCount(img, out) > 500);
  check(
      'alpha preserved',
      out.pixels
          .asMap()
          .entries
          .every((e) => e.key % 4 != 3 || e.value == 255));
  check(
      'corner column untouched',
      List<int>.generate(96, (y) => y)
          .every((y) => out.channel(0, y, 0) == img.channel(0, y, 0)));
  final lipY = ((0.5 + 0.55 * 0.36) * 96).floor();
  check('lipstick reddens lips via mediapipe topology',
      out.channel(55, lipY, 0) > img.channel(55, lipY, 0));
  final identity = pipeline.applyCpu(img, BeautySettings.identity,
      face: face, topology: topo);
  check('identity unchanged', diffCount(img, identity) == 0);

  // Low confidence fails closed through the whole chain.
  final low =
      convertMediaPipeFace(syntheticMediaPipeFace(confidence: 0.2)).face;
  final lowPlan = pipeline.plan(settings, face: low);
  check('low confidence drops landmark passes',
      !lowPlan.faceUsable && !lowPlan.passes.contains(BeautyPass.reshape));
  final lowOut = pipeline.applyCpu(
      img,
      BeautySettings(strengths: const <BeautyParameter, int>{
        BeautyParameter.lipstick: 100,
      }),
      face: low,
      topology: topo);
  check('low confidence render is identity for makeup',
      diffCount(img, lowOut) == 0);

  stdout.writeln('landmark adapter: $_passed passed, $_failed failed');
  if (_failed > 0) exit(1);
}
