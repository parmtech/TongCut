import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:mediapipe_vision/mediapipe_vision.dart' as mp;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart';

/// On-device face landmark detection for beauty (slice 18).
///
/// Owner approved MediaPipe Face Landmarker 2026-12-29
/// (docs/BEAUTY_MODEL_LICENCES.md). The model file is not in git
/// (3.7 MB blob rejected by the upload path); it is fetched
/// pinned at build time by `tools/fetch_beauty_model.py`
/// (size + SHA-256 verified, fail-closed) and bundled into the
/// app as `assets/mediapipe/face_landmarker.task` (Apache-2.0
/// code + weights), then re-verified by size + SHA-256 against
/// [mediaPipeFaceLandmarkerRecord] before first inference, and
/// never downloaded at runtime ([mp.ModelStore.allowDownloads]
/// stays false; we pass model bytes explicitly).
///
/// Metrics: MediaPipe Tasks sends API performance/usage metrics
/// to Google and exposes no opt-out API. The owner accepted this,
/// preferring disabled where possible; TongCut mitigations are
/// structural — no INTERNET permission on Android, no macOS
/// network-client entitlement, no runtime downloads. Input frames
/// and landmarks never leave the device (see
/// [mediaPipeMetricsDisclosure], shown in Settings > Privacy).
///
/// Failure is labelled, never silent: any platform-floor,
/// runtime, model-integrity or inference failure returns
/// [BeautyDetection.unavailableReason] and callers keep the
/// saved-not-applied warning. No synthetic landmarks are ever
/// substituted on a real frame.

/// Asset key of the bundled model.
const String kFaceLandmarkerAsset = 'assets/mediapipe/face_landmarker.task';

/// Confidence recorded for a returned face. Face Landmarker does
/// not emit a per-face score; a returned face has passed the
/// configured detection + presence thresholds (0.5), so 0.5 is
/// the honest floor value — exactly [minFaceConfidence], never an
/// invented higher score.
const double kFaceLandmarkerThresholdConfidence = 0.5;

/// Detection outcome for one frame.
class BeautyDetection {
  const BeautyDetection({required this.faces, this.unavailableReason});

  /// Converted 468-point faces (empty when none/unavailable).
  final List<FaceLandmarkSet> faces;

  /// Non-null when detection could not run at all (labelled
  /// fallback); null means it ran, possibly finding no face.
  final String? unavailableReason;

  bool get available => unavailableReason == null;
}

/// Injectable detector seam for tests (synthetic faces) and the
/// real MediaPipe implementation.
abstract class BeautyLandmarkDetector {
  Future<BeautyDetection> detect(RgbaImage frame);
  Future<void> dispose();
}

/// Test detector returning fixed faces / a fixed unavailable
/// reason. Never used in production wiring.
class FixedBeautyDetector implements BeautyLandmarkDetector {
  const FixedBeautyDetector({this.faces = const [], this.unavailableReason});

  final List<FaceLandmarkSet> faces;
  final String? unavailableReason;

  @override
  Future<BeautyDetection> detect(RgbaImage frame) async =>
      BeautyDetection(faces: faces, unavailableReason: unavailableReason);

  @override
  Future<void> dispose() async {}
}

/// Real detector over Google's `mediapipe_vision` Face Landmarker.
class MediaPipeBeautyDetector implements BeautyLandmarkDetector {
  MediaPipeBeautyDetector({this.maxFaces = 4});

  final int maxFaces;
  mp.FaceLandmarker? _task;
  String? _initFailure;
  bool _disposed = false;

  static BeautyPlatform _platform() {
    if (Platform.isAndroid) return BeautyPlatform.android;
    if (Platform.isIOS) return BeautyPlatform.ios;
    if (Platform.isMacOS) return BeautyPlatform.macos;
    if (Platform.isWindows) return BeautyPlatform.windows;
    if (Platform.isLinux) return BeautyPlatform.linux;
    return BeautyPlatform.other;
  }

  Future<String?> _ensureTask() async {
    if (_task != null) return null;
    if (_initFailure != null) return _initFailure;
    try {
      final gate = approvedBeautyGate();
      if (!gate.ready) {
        return _initFailure = gate.blockers.join('; ');
      }
      // Known-floor gating where the OS version is readable from
      // Dart; otherwise the runtime refuses and we label it.
      final eligibility = beautyPlatformEligibility(
        platform: _platform(),
        iosMajorVersion: Platform.isIOS
            ? int.tryParse(Platform.operatingSystemVersion.split('.').first)
            : null,
        macosMajorVersion: Platform.isMacOS
            ? int.tryParse(
                Platform.operatingSystemVersion
                    .replaceAll(RegExp(r'[^0-9.]'), '')
                    .split('.')
                    .first,
              )
            : null,
      );
      if (!eligibility.eligible) return _initFailure = eligibility.reason;
      final data = await rootBundle.load(kFaceLandmarkerAsset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final record = mediaPipeFaceLandmarkerRecord;
      if (bytes.length != record.expectedBytes ||
          assets.sha256Hex(bytes) != record.expectedSha256) {
        return _initFailure =
            'bundled face model failed its SHA-256 integrity check';
      }
      // Belt and braces: never allow a runtime model download.
      mp.ModelStore.allowDownloads = false;
      _task = await mp.FaceLandmarker.create(
        mp.FaceLandmarkerOptions(
          modelBytes: bytes,
          numFaces: maxFaces,
          minFaceDetectionConfidence: kFaceLandmarkerThresholdConfidence,
          minFacePresenceConfidence: kFaceLandmarkerThresholdConfidence,
          minTrackingConfidence: kFaceLandmarkerThresholdConfidence,
        ),
      );
      return null;
    } on Object catch (e) {
      // RuntimeUnavailableException (platform floor/arch),
      // TaskException, asset errors: all labelled unavailable.
      return _initFailure = '$e';
    }
  }

  @override
  Future<BeautyDetection> detect(RgbaImage frame) async {
    if (_disposed) {
      return const BeautyDetection(
        faces: [],
        unavailableReason: 'detector disposed',
      );
    }
    final failure = await _ensureTask();
    if (failure != null) {
      return BeautyDetection(faces: const [], unavailableReason: failure);
    }
    try {
      final result = await _task!.detect(
        mp.VisionImage.fromPixels(
          pixels: Uint8List.fromList(frame.pixels),
          width: frame.width,
          height: frame.height,
          format: mp.VisionPixelFormat.rgba,
        ),
      );
      final faces = <FaceLandmarkSet>[];
      for (final landmarks in result.faceLandmarks) {
        if (landmarks.length != mediaPipeLandmarkCount) {
          return BeautyDetection(
            faces: const [],
            unavailableReason:
                'face model returned ${landmarks.length} landmarks, '
                'expected $mediaPipeLandmarkCount',
          );
        }
        faces.add(
          convertMediaPipeFace(
            RawMediaPipeFace(
              points: [for (final p in landmarks) LandmarkPoint(p.x, p.y, p.z)],
              confidence: kFaceLandmarkerThresholdConfidence,
            ),
          ).face,
        );
      }
      return BeautyDetection(faces: faces);
    } on Object catch (e) {
      return BeautyDetection(faces: const [], unavailableReason: '$e');
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _task?.dispose();
    _task = null;
  }
}

/// Shared production detector (lazy; model loads on first use).
final MediaPipeBeautyDetector sharedBeautyDetector = MediaPipeBeautyDetector();

/// Detect + apply in one call: the single path clip preview,
/// photo preview/export and video export pre-render share, so
/// preview = export content by construction.
Future<BeautyFrameResult> detectAndApplyBeauty(
  RgbaImage frame,
  BeautySettings settings, {
  BeautyLandmarkDetector? detector,
}) async {
  if (settings.isIdentity) {
    return applyBeautyToFrame(frame, settings, faces: const []);
  }
  final detection = await (detector ?? sharedBeautyDetector).detect(frame);
  return applyBeautyToFrame(
    frame,
    settings,
    faces: detection.faces,
    detectorUnavailableReason: detection.unavailableReason,
  );
}
