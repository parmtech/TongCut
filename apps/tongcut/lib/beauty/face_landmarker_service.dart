import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart'
    show Utf8, Utf16, StringUtf8Pointer, StringUtf16Pointer;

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
/// to Google and exposes no opt-out API. The owner accepted this
/// (2026-12-29), preferring disabled where possible, so TongCut
/// blocks first and discloses the rest (slice 20): no INTERNET
/// permission on Android, no macOS network-client entitlement,
/// and on desktop (Linux/Windows/macOS) the process proxy
/// environment is pointed at a dead loopback address before the
/// runtime starts ([blockMediaPipeMetricsOnDesktop]), which
/// stopped the metrics connection in a Linux test build while
/// detection kept working (capture record:
/// docs/BEAUTY_METRICS_CAPTURE.md). Where the proxy block is the
/// only block (Linux/Windows) and it cannot be applied, beauty
/// fails closed with a labelled reason instead of starting the
/// runtime unblocked. iOS has no equivalent block, so metrics
/// may still be sent there — disclosed, never hidden. No runtime
/// downloads. Input frames and landmarks never leave the device
/// (see [mediaPipeMetricsDisclosure], shown in Settings >
/// Privacy). Do not claim "nothing leaves the device".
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
        // Slice E (9.5): mediapipe_vision ships no macos/x64
        // library, so on an Intel Mac beauty is labelled
        // unavailable here instead of failing inside the runtime
        // (the shipped macOS app is arm64-only; this also covers
        // any future universal build running its Intel slice).
        macosAppleSilicon: Platform.isMacOS
            ? Abi.current() == Abi.macosArm64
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
      // Desktop metrics block: before the native runtime starts.
      // Fail closed where the proxy block is the only block
      // (Linux/Windows): if it cannot be applied, do not start
      // the runtime and label why. On macOS the sandbox (no
      // network-client entitlement) is the primary block and the
      // proxy block is belt-and-braces, so a proxy failure there
      // does not disable beauty.
      final metricsBlocked = blockMediaPipeMetricsOnDesktop();
      if (!metricsBlocked && (Platform.isLinux || Platform.isWindows)) {
        return _initFailure =
            'desktop MediaPipe metrics block could not be applied, '
            'so beauty was not started (fail-closed)';
      }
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

/// Dead loopback proxy the desktop metrics block points at
/// (port 9, discard; nothing listens there in a normal install).
const String kDeadProxyUrl = 'http://127.0.0.1:9';

/// Proxy variables the MediaPipe runtime's metrics client reads.
/// `no_proxy`/`NO_PROXY` are cleared so a pre-existing bypass list
/// cannot route the metrics host around the dead proxy.
const List<String> kMetricsProxyKeys = [
  'https_proxy',
  'http_proxy',
  'HTTPS_PROXY',
  'HTTP_PROXY',
  'ALL_PROXY',
  'all_proxy',
];

/// Points the process proxy environment at a dead loopback address
/// so the MediaPipe runtime's metrics client cannot reach Google.
///
/// Mechanism extracted from the parallel slice-18 worker's verified
/// implementation (beauty18) and adapted onto the landed slice-18
/// code in slice 20. Verified on Linux (2026-12-29, strace network
/// capture of a test build): without this, creating the landmarker
/// opened a TLS connection to play.googleapis.com:443; with the
/// proxy variables set in-process before `FaceLandmarker.create`,
/// no external connection was made and detection still returned
/// 478 landmarks. Capture record: docs/BEAUTY_METRICS_CAPTURE.md.
/// TongCut itself has no network features, so nothing else in the
/// process needs a proxy; this overwrites any proxy the user had
/// set for the app process only.
///
/// Desktop only: Android is blocked by the missing INTERNET
/// permission, macOS additionally by its sandbox, and iOS has no
/// equivalent block (disclosed, not hidden). Returns true only
/// when every variable was set successfully (libc return codes
/// checked); false on non-desktop platforms and on any failure,
/// so the caller can fail closed where this is the only block.
bool blockMediaPipeMetricsOnDesktop() {
  if (!(Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
    return false;
  }
  try {
    if (Platform.isWindows) {
      final putenv = DynamicLibrary.process()
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Pointer<Utf8>),
            int Function(Pointer<Utf8>, Pointer<Utf8>)
          >('_putenv_s');
      // _putenv_s updates only the CRT environment; native code
      // reading GetEnvironmentVariable (the Win32 environment
      // block) does not see it. The slice C Windows capture
      // (PR #152 CI) proved the CRT-only block insufficient:
      // the metrics client still reached Google. Set both.
      final setEnvVar = DynamicLibrary.open('kernel32.dll')
          .lookupFunction<
            Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
            int Function(Pointer<Utf16>, Pointer<Utf16>)
          >('SetEnvironmentVariableW');
      for (final key in kMetricsProxyKeys) {
        // Intentionally not freed: some libc setenv/putenv
        // implementations keep the pointer; a handful of tiny
        // strings for the process lifetime is the safe trade.
        if (putenv(key.toNativeUtf8(), kDeadProxyUrl.toNativeUtf8()) != 0 ||
            setEnvVar(key.toNativeUtf16(), kDeadProxyUrl.toNativeUtf16()) ==
                0) {
          return false;
        }
      }
      // Clear any proxy-bypass list (see kMetricsProxyKeys).
      if (putenv('no_proxy'.toNativeUtf8(), ''.toNativeUtf8()) != 0 ||
          putenv('NO_PROXY'.toNativeUtf8(), ''.toNativeUtf8()) != 0 ||
          setEnvVar('no_proxy'.toNativeUtf16(), ''.toNativeUtf16()) == 0 ||
          setEnvVar('NO_PROXY'.toNativeUtf16(), ''.toNativeUtf16()) == 0) {
        return false;
      }
    } else {
      final setenv = DynamicLibrary.process()
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
            int Function(Pointer<Utf8>, Pointer<Utf8>, int)
          >('setenv');
      for (final key in kMetricsProxyKeys) {
        // Intentionally not freed (see Windows branch).
        if (setenv(key.toNativeUtf8(), kDeadProxyUrl.toNativeUtf8(), 1) != 0) {
          return false;
        }
      }
      if (setenv('no_proxy'.toNativeUtf8(), ''.toNativeUtf8(), 1) != 0 ||
          setenv('NO_PROXY'.toNativeUtf8(), ''.toNativeUtf8(), 1) != 0) {
        return false;
      }
    }
    return true;
  } on Object {
    return false;
  }
}
