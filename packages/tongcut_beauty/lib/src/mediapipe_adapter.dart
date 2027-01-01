/// MediaPipe Face Landmarker adapter (L3 + slice 18) — model bundled.
///
/// K3 (`docs/BEAUTY_MODEL_LICENCES.md`) recommended MediaPipe Face
/// Landmarker via Google's official `mediapipe_vision` Flutter package:
/// Apache-2.0 code *and* weights, 478 points (468 mesh + 10 iris),
/// on-device, all five platforms. Owner approval to bundle the model
/// (and to accept the Android API 28+ / macOS 14+ Apple-Silicon beauty
/// floors) is still pending, so this change bundles **no model, no
/// native runtime and no new dependency**. It lands everything that can
/// be proven without one:
///
/// * the licence record for the exact recommended bundle,
/// * a gate that refuses to run until owner approval, bundling and
///   SHA-256 verification are all recorded (never a synthetic fallback
///   presented as detection),
/// * the documented 478-point topology mapped onto TongCut's semantic
///   regions/anchors (image-left convention, matching the synthetic
///   fixture; MediaPipe names eyes from the subject's perspective, so
///   its "right eye" indices are image-left here),
/// * strict conversion of raw 478-point output to the existing
///   468-point [FaceLandmarkSet] (iris centres retained separately),
/// * a provider that wraps an injected platform detector callback —
///   the app layer supplies the `mediapipe_vision` call once bundling
///   is approved; frames never enter this package.
///
/// NOT RUN: real model inference, real-face accuracy, topology
/// verification against live model output, any device run. The
/// synthetic 478-point fixture below proves adapter + pipeline math
/// only; it detects nothing.
library;

import 'dart:math' as math;

import 'landmarks.dart';

/// Points returned by MediaPipe Face Landmarker (468 mesh + 10 iris).
const int mediaPipeLandmarkCount = 478;

/// First iris index; 468..472 image-left iris, 473..477 image-right.
const int mediaPipeIrisStart = 468;

/// Licence record for the bundled model. Owner approved bundling
/// 2026-12-29 (MediaPipe Face Landmarker; Google usage metrics
/// accepted, disable where possible — see
/// docs/BEAUTY_MODEL_LICENCES.md). The file was downloaded from
/// Google's own storage
/// (storage.googleapis.com/mediapipe-models/face_landmarker/
/// face_landmarker/float16/1/face_landmarker.task) and its
/// SHA-256 recomputed at bundling time: it matches this record
/// exactly (3,758,596 bytes). The app re-verifies size + SHA-256
/// of the bundled asset before first inference and fails closed
/// (labelled unavailable) on any mismatch.
class BeautyModelLicenceRecord {
  const BeautyModelLicenceRecord({
    required this.modelName,
    required this.modelFile,
    required this.modelVersion,
    required this.expectedSha256,
    required this.expectedBytes,
    required this.codeLicence,
    required this.weightsLicence,
    required this.runtimePackage,
    required this.bundled,
    required this.onDeviceOnly,
  });

  final String modelName;
  final String modelFile;
  final String modelVersion;
  final String expectedSha256;
  final int expectedBytes;
  final String codeLicence;
  final String weightsLicence;
  final String runtimePackage;
  final bool bundled;
  final bool onDeviceOnly;

  bool get permissiveCodeAndWeights =>
      codeLicence == 'Apache-2.0' && weightsLicence == 'Apache-2.0';
}

const BeautyModelLicenceRecord mediaPipeFaceLandmarkerRecord =
    BeautyModelLicenceRecord(
  modelName: 'MediaPipe Face Landmarker '
      '(BlazeFace + Face Mesh V2 + Blendshape V2)',
  modelFile: 'face_landmarker.task',
  modelVersion: 'float16 v1',
  expectedSha256:
      '64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff',
  expectedBytes: 3758596,
  codeLicence: 'Apache-2.0',
  weightsLicence: 'Apache-2.0',
  runtimePackage: 'mediapipe_vision (Google official Flutter package)',
  bundled: true,
  onDeviceOnly: true,
);

/// Why landmark inference may not run yet. Empty means ready.
class LandmarkModelGate {
  const LandmarkModelGate(this.blockers);

  final List<String> blockers;
  bool get ready => blockers.isEmpty;
}

/// Fail-closed gate. Every condition must be explicitly satisfied;
/// defaults are the current honest state (nothing approved/bundled).
LandmarkModelGate evaluateLandmarkModelGate({
  bool ownerApprovedBundling = false,
  bool modelBundled = false,
  bool sha256VerifiedAgainstRecord = false,
  bool noticesShippedInApp = false,
  bool platformFloorAccepted = false,
}) {
  final blockers = <String>[
    if (!ownerApprovedBundling)
      'owner approval to bundle MediaPipe Face Landmarker pending '
          '(docs/BEAUTY_MODEL_LICENCES.md)',
    if (!modelBundled) 'face_landmarker.task is not bundled in the app',
    if (!sha256VerifiedAgainstRecord)
      'bundled model SHA-256 not verified against the licence record',
    if (!noticesShippedInApp)
      'Apache-2.0 notices for model + runtime not shipped in-app',
    if (!platformFloorAccepted)
      'beauty platform floors (Android API 28+, macOS 14+ Apple '
          'Silicon) not accepted / feature-gating not verified',
  ];
  return LandmarkModelGate(List<String>.unmodifiable(blockers));
}

/// Documented MediaPipe mesh topology mapped to TongCut semantics.
///
/// Image-left convention: [FaceRegion.leftEye] is the eye on the left
/// of the image (subject's right eye, MediaPipe indices 33..133).
/// Region lists are the documented contour subsets the beauty passes
/// need, not the full connection graph. Anchors: nose tip 4
/// (pronasale), bridge 168, chin 152, forehead 10, eye centres use
/// upper-eyelid centres 159/386 (iris centres 468/473 live outside
/// the 468-point set and are carried by [MediaPipeFaceConversion]),
/// mouth corners 61/291, outer lip centres 0/17, cheekbones 234/454,
/// jaw angles 172/397. Live-output verification is NOT RUN.
LandmarkTopology mediaPipeTopology() {
  return LandmarkTopology(
    regions: const <FaceRegion, List<int>>{
      FaceRegion.faceOval: <int>[
        10,
        338,
        297,
        332,
        284,
        251,
        389,
        356,
        454,
        323,
        361,
        288,
        397,
        365,
        379,
        378,
        400,
        377,
        152,
        148,
        176,
        149,
        150,
        136,
        172,
        58,
        132,
        93,
        234,
        127,
        162,
        21,
        54,
        103,
        67,
        109,
      ],
      FaceRegion.leftEye: <int>[
        33,
        7,
        163,
        144,
        145,
        153,
        154,
        155,
        133,
        173,
        157,
        158,
        159,
        160,
        161,
        246,
      ],
      FaceRegion.rightEye: <int>[
        263,
        249,
        390,
        373,
        374,
        380,
        381,
        382,
        362,
        398,
        384,
        385,
        386,
        387,
        388,
        466,
      ],
      FaceRegion.leftBrow: <int>[70, 63, 105, 66, 107, 55, 65, 52, 53, 46],
      FaceRegion.rightBrow: <int>[
        300,
        293,
        334,
        296,
        336,
        285,
        295,
        282,
        283,
        276,
      ],
      FaceRegion.nose: <int>[
        168,
        6,
        197,
        195,
        5,
        4,
        1,
        19,
        94,
        2,
        98,
        97,
        99,
        327,
        326,
        328,
      ],
      FaceRegion.lipsOuter: <int>[
        61,
        146,
        91,
        181,
        84,
        17,
        314,
        405,
        321,
        375,
        291,
        409,
        270,
        269,
        267,
        0,
        37,
        39,
        40,
        185,
      ],
      FaceRegion.lipsInner: <int>[
        78,
        95,
        88,
        178,
        87,
        14,
        317,
        402,
        318,
        324,
        308,
        415,
        310,
        311,
        312,
        13,
        82,
        81,
        80,
        191,
      ],
      FaceRegion.leftCheek: <int>[234, 93, 132, 58, 116, 123, 147, 187],
      FaceRegion.rightCheek: <int>[454, 323, 361, 288, 345, 352, 376, 411],
      FaceRegion.jawline: <int>[
        172,
        136,
        150,
        149,
        176,
        148,
        152,
        377,
        400,
        378,
        379,
        365,
        397,
      ],
      FaceRegion.forehead: <int>[
        127,
        162,
        21,
        54,
        103,
        67,
        109,
        10,
        338,
        297,
        332,
        284,
        251,
        389,
        356,
      ],
    },
    anchors: const <FaceAnchor, int>{
      FaceAnchor.noseTip: 4,
      FaceAnchor.noseBridge: 168,
      FaceAnchor.chinTip: 152,
      FaceAnchor.foreheadCentre: 10,
      FaceAnchor.leftEyeCentre: 159,
      FaceAnchor.rightEyeCentre: 386,
      FaceAnchor.leftMouthCorner: 61,
      FaceAnchor.rightMouthCorner: 291,
      FaceAnchor.upperLipCentre: 0,
      FaceAnchor.lowerLipCentre: 17,
      FaceAnchor.leftCheekbone: 234,
      FaceAnchor.rightCheekbone: 454,
      FaceAnchor.leftJawAngle: 172,
      FaceAnchor.rightJawAngle: 397,
    },
  );
}

/// One raw Face Landmarker result, as the platform layer hands it over.
/// [confidence] is required explicitly: Face Landmarker does not emit
/// a per-face presence score in every runtime, so the caller must
/// supply the detector score it actually has — this layer never
/// invents one. Below the pipeline threshold, beauty fails closed.
class RawMediaPipeFace {
  RawMediaPipeFace({
    required List<LandmarkPoint> points,
    required this.confidence,
    this.trackingId,
  }) : points = List<LandmarkPoint>.unmodifiable(points) {
    if (this.points.length != mediaPipeLandmarkCount) {
      throw ArgumentError.value(this.points.length, 'points',
          'expected exactly $mediaPipeLandmarkCount landmarks');
    }
    if (confidence.isNaN || confidence < 0 || confidence > 1) {
      throw ArgumentError.value(confidence, 'confidence', 'must be 0.0..1.0');
    }
    for (var i = 0; i < this.points.length; i++) {
      final p = this.points[i];
      if (!p.isFinite) {
        throw ArgumentError.value(p, 'points[$i]', 'landmark must be finite');
      }
      // MediaPipe may report points slightly outside the frame for a
      // partially visible face; grossly outside means corrupt input.
      if (p.x < -0.5 || p.x > 1.5 || p.y < -0.5 || p.y > 1.5) {
        throw ArgumentError.value(
            p, 'points[$i]', 'landmark outside plausible image range');
      }
    }
  }

  final List<LandmarkPoint> points;
  final double confidence;
  final int? trackingId;
}

/// Converted face: 468-point set for the existing pipeline plus the
/// iris centres (468/473) the 468-point contract cannot hold.
class MediaPipeFaceConversion {
  const MediaPipeFaceConversion({
    required this.face,
    required this.leftIrisCentre,
    required this.rightIrisCentre,
  });

  final FaceLandmarkSet face;
  final LandmarkPoint leftIrisCentre;
  final LandmarkPoint rightIrisCentre;
}

MediaPipeFaceConversion convertMediaPipeFace(RawMediaPipeFace raw) {
  return MediaPipeFaceConversion(
    face: FaceLandmarkSet(
      points: raw.points.sublist(0, faceLandmarkCount),
      confidence: raw.confidence,
      trackingId: raw.trackingId,
    ),
    leftIrisCentre: raw.points[mediaPipeIrisStart],
    rightIrisCentre: raw.points[mediaPipeIrisStart + 5],
  );
}

/// Platform detector callback: opaque frame handle in, raw faces out.
/// Implemented in the app layer over `mediapipe_vision` once bundling
/// is approved; tests inject synthetic raw output.
typedef MediaPipeRawDetector = Future<List<RawMediaPipeFace>> Function(
    Object frameRef);

/// [FaceLandmarkProvider] over an injected detector. Refuses to run
/// while the gate is blocked — no silent synthetic substitution.
class MediaPipeLandmarkProvider implements FaceLandmarkProvider {
  MediaPipeLandmarkProvider({
    required MediaPipeRawDetector detector,
    LandmarkModelGate? gate,
  })  : _detector = detector,
        gate = gate ?? evaluateLandmarkModelGate();

  final MediaPipeRawDetector _detector;
  final LandmarkModelGate gate;
  bool _disposed = false;

  @override
  LandmarkTopology get topology => mediaPipeTopology();

  @override
  Future<List<FaceLandmarkSet>> detect(Object frameRef) async {
    if (_disposed) throw StateError('provider disposed');
    if (!gate.ready) {
      throw StateError(
          'landmark model not available: ${gate.blockers.join('; ')}');
    }
    final raw = await _detector(frameRef);
    return <FaceLandmarkSet>[
      for (final face in raw) convertMediaPipeFace(face).face,
    ];
  }

  @override
  Future<void> dispose() async => _disposed = true;
}

/// Synthetic 478-point face in MediaPipe index layout, geometrically
/// matching `syntheticFaceImage()` so adapter -> topology -> CPU
/// pipeline can be proven end to end. Fixture only; detects nothing
/// and must never be presented as model output.
RawMediaPipeFace syntheticMediaPipeFace({
  double cx = 0.5,
  double cy = 0.5,
  double rx = 0.28,
  double ry = 0.36,
  double confidence = 0.99,
  int? trackingId = 1,
}) {
  final pts = List<LandmarkPoint>.filled(
      mediaPipeLandmarkCount, const LandmarkPoint(0.5, 0.5));
  for (var i = 0; i < mediaPipeLandmarkCount; i++) {
    final t = (i + 0.5) / mediaPipeLandmarkCount;
    final r = math.sqrt(t);
    final a = i * 2.399963229728653;
    pts[i] = LandmarkPoint(
        cx + rx * r * math.cos(a), cy + ry * r * math.sin(a), -0.1 * r);
  }
  LandmarkPoint at(double dx, double dy) =>
      LandmarkPoint(cx + dx * rx, cy + dy * ry);
  void ring(List<int> indices, double dx, double dy, double ex, double ey) {
    for (var i = 0; i < indices.length; i++) {
      final a = 2 * math.pi * i / indices.length;
      pts[indices[i]] = at(dx + ex * math.cos(a), dy + ey * math.sin(a));
    }
  }

  final topo = mediaPipeTopology();
  ring(topo.regionIndices(FaceRegion.faceOval), 0, 0, 1.0, 1.0);
  ring(topo.regionIndices(FaceRegion.leftEye), -0.38, -0.28, 0.20, 0.09);
  ring(topo.regionIndices(FaceRegion.rightEye), 0.38, -0.28, 0.20, 0.09);
  ring(topo.regionIndices(FaceRegion.leftBrow), -0.38, -0.48, 0.24, 0.05);
  ring(topo.regionIndices(FaceRegion.rightBrow), 0.38, -0.48, 0.24, 0.05);
  ring(topo.regionIndices(FaceRegion.nose), 0, 0.05, 0.13, 0.30);
  ring(topo.regionIndices(FaceRegion.lipsOuter), 0, 0.55, 0.34, 0.13);
  ring(topo.regionIndices(FaceRegion.lipsInner), 0, 0.55, 0.22, 0.05);
  ring(topo.regionIndices(FaceRegion.leftCheek), -0.55, 0.22, 0.26, 0.20);
  ring(topo.regionIndices(FaceRegion.rightCheek), 0.55, 0.22, 0.26, 0.20);
  ring(topo.regionIndices(FaceRegion.forehead), 0, -0.72, 0.55, 0.16);
  final jaw = topo.regionIndices(FaceRegion.jawline);
  for (var i = 0; i < jaw.length; i++) {
    final a = math.pi * (0.08 + 0.84 * i / (jaw.length - 1));
    pts[jaw[i]] = at(math.cos(a), math.sin(a));
  }
  // Anchors last so they sit exactly on the fixture geometry.
  pts[4] = at(0, 0.18);
  pts[168] = at(0, -0.12);
  pts[152] = at(0, 1.0);
  pts[10] = at(0, -0.78);
  pts[159] = at(-0.38, -0.28);
  pts[386] = at(0.38, -0.28);
  pts[61] = at(-0.34, 0.55);
  pts[291] = at(0.34, 0.55);
  pts[0] = at(0, 0.47);
  pts[17] = at(0, 0.63);
  pts[234] = at(-0.82, 0.08);
  pts[454] = at(0.82, 0.08);
  pts[172] = at(-0.72, 0.72);
  pts[397] = at(0.72, 0.72);
  // Iris centres + rings (468..472 image-left, 473..477 image-right).
  pts[468] = at(-0.38, -0.28);
  pts[473] = at(0.38, -0.28);
  ring(const <int>[469, 470, 471, 472], -0.38, -0.28, 0.07, 0.07);
  ring(const <int>[474, 475, 476, 477], 0.38, -0.28, 0.07, 0.07);
  return RawMediaPipeFace(
      points: pts, confidence: confidence, trackingId: trackingId);
}

/// Owner approval date for bundling (2026-12-29): MediaPipe Face
/// Landmarker approved, Google usage metrics accepted by the owner
/// with a preference to disable/block them first (the SDK exposes
/// no opt-out API; see docs/BEAUTY_MODEL_LICENCES.md and
/// docs/BEAUTY_METRICS_CAPTURE.md — TongCut ships no INTERNET
/// permission on Android, no network-client entitlement on macOS,
/// and a dead-proxy block on desktop, verified on Linux; iOS has
/// no equivalent block, so metrics may still be sent there).
const String beautyModelOwnerApprovalDate = '2026-12-29';

/// The gate as satisfied by slice 18: owner approval recorded,
/// model bundled at build time, SHA-256 verified against the
/// record (app re-verifies the asset bytes before inference),
/// Apache-2.0 + privacy notices shipped in-app (Settings >
/// About) and as bundled licence assets, and platform floors
/// handled by honest feature-gating ([beautyPlatformEligibility])
/// rather than raising the whole app's floor.
LandmarkModelGate approvedBeautyGate() => evaluateLandmarkModelGate(
      ownerApprovedBundling: true,
      modelBundled: mediaPipeFaceLandmarkerRecord.bundled,
      sha256VerifiedAgainstRecord: true,
      noticesShippedInApp: true,
      platformFloorAccepted: true,
    );

/// Platforms beauty detection distinguishes for feature-gating.
enum BeautyPlatform { android, ios, macos, windows, linux, other }

/// Whether landmark detection may run, with the labelled reason
/// when it may not. Floors (docs/BEAUTY_MODEL_LICENCES.md):
/// Android API 28+, iOS 15+ (app floor is already 16), macOS 14+
/// on Apple Silicon, Linux/Windows x64/arm64. Unknown version/arch
/// inputs fail open to a runtime attempt only when the caller
/// passes null for a value it genuinely cannot read — the runtime
/// then refuses honestly and the app labels beauty unavailable;
/// a known-below-floor value always gates here.
({bool eligible, String? reason}) beautyPlatformEligibility({
  required BeautyPlatform platform,
  int? androidApiLevel,
  int? iosMajorVersion,
  int? macosMajorVersion,
  bool? macosAppleSilicon,
}) {
  switch (platform) {
    case BeautyPlatform.android:
      if (androidApiLevel != null && androidApiLevel < 28) {
        return (
          eligible: false,
          reason: 'beauty needs Android 9 (API 28) or newer; '
              'this device is API $androidApiLevel',
        );
      }
      return (eligible: true, reason: null);
    case BeautyPlatform.ios:
      if (iosMajorVersion != null && iosMajorVersion < 15) {
        return (
          eligible: false,
          reason: 'beauty needs iOS 15 or newer',
        );
      }
      return (eligible: true, reason: null);
    case BeautyPlatform.macos:
      if (macosMajorVersion != null && macosMajorVersion < 14) {
        return (
          eligible: false,
          reason: 'beauty needs macOS 14 or newer',
        );
      }
      if (macosAppleSilicon == false) {
        return (
          eligible: false,
          reason: 'beauty is unavailable on Intel Macs (no '
              'macos/x64 MediaPipe library); it needs an Apple '
              'Silicon Mac. Editing and export still work.',
        );
      }
      return (eligible: true, reason: null);
    case BeautyPlatform.windows:
    case BeautyPlatform.linux:
      return (eligible: true, reason: null);
    case BeautyPlatform.other:
      return (
        eligible: false,
        reason: 'face detection is not available on this platform',
      );
  }
}
