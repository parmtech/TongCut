/// On-device-only privacy guarantee for beauty features (S15).
///
/// Face frames, landmarks and beauty settings are biometric-adjacent
/// data. The guarantee is structural, not just a promise:
///
/// * This package has zero dependencies and imports nothing beyond
///   `dart:core` / `dart:math` — there are no network types to call.
///   (A test scans `lib/` for forbidden imports/identifiers.)
/// * [FaceLandmarkProvider] receives an opaque frame handle and returns
///   points; frames never enter this layer, so nothing here can upload
///   them.
/// * Landmarks are ephemeral per-frame data: the model has no
///   serialisation for landmark sets, by design. Only the user's chosen
///   strengths/colours persist, inside their own project file.
///
/// The platform layer must uphold the same rules when it implements
/// detection and shaders: on-device inference only, no telemetry of
/// frames/landmarks/settings, no cloud beauty processing.
library;

/// Where a piece of beauty data is allowed to go.
enum DataFlow {
  /// Computed and discarded on the device, per frame.
  ephemeralOnDevice,

  /// Stored only inside the user's own project file on the device.
  userProjectFile,

  /// Never allowed for beauty data. Present so audits can assert its
  /// absence explicitly.
  network,
}

/// The recorded guarantee, asserted by tests and shown in-app copy.
class BeautyPrivacyGuarantee {
  const BeautyPrivacyGuarantee({
    required this.networkAllowed,
    required this.telemetryAllowed,
    required this.landmarkFlow,
    required this.settingsFlow,
    required this.frameFlow,
    required this.summary,
  });

  final bool networkAllowed;
  final bool telemetryAllowed;
  final DataFlow landmarkFlow;
  final DataFlow settingsFlow;
  final DataFlow frameFlow;
  final String summary;

  bool get isOnDeviceOnly =>
      !networkAllowed &&
      !telemetryAllowed &&
      landmarkFlow != DataFlow.network &&
      settingsFlow != DataFlow.network &&
      frameFlow != DataFlow.network;
}

/// The single guarantee this package ships under. Changing any field is
/// a product/privacy decision, not a refactor.
const BeautyPrivacyGuarantee beautyPrivacyGuarantee = BeautyPrivacyGuarantee(
  networkAllowed: false,
  telemetryAllowed: false,
  landmarkFlow: DataFlow.ephemeralOnDevice,
  settingsFlow: DataFlow.userProjectFile,
  frameFlow: DataFlow.ephemeralOnDevice,
  summary: 'Beauty runs on your device: photos and video are never '
      'uploaded, and face landmarks are computed per frame and '
      'discarded. Google MediaPipe may send performance metrics '
      'where the platform cannot block them (see Privacy Policy).',
);

/// Import/identifier fragments that must never appear under `lib/`.
/// The test suite scans the sources for these.
const List<String> forbiddenNetworkFragments = <String>[
  'dart:io',
  'HttpClient',
  'HttpRequest',
  'WebSocket',
  'Socket',
  'package:http',
  'package:dio',
  'Uri.parse',
  'fetch(',
];

/// Disclosure for the one exception to "no telemetry": Google's
/// MediaPipe Tasks runtime sends API performance/usage metrics to
/// Google and exposes no opt-out API (owner accepted this
/// 2026-12-29, preferring disabled where possible). Input frames
/// and landmarks are never sent. TongCut blocks first (slice 20):
/// no INTERNET permission on Android, no macOS network-client
/// entitlement, and on desktop (Linux/Windows/macOS) the process
/// proxy environment is pointed at a dead loopback address before
/// the runtime starts (verified on Linux by network capture,
/// docs/BEAUTY_METRICS_CAPTURE.md; Windows/macOS same mechanism,
/// capture NOT RUN there). iOS has no equivalent block, so
/// metrics may still be sent there. No runtime model download
/// (model bundled, verified by SHA-256). Shown in Settings >
/// Privacy and the store privacy wording.
const String mediaPipeMetricsDisclosure =
    'Beauty face detection runs on your device with Google '
    'MediaPipe. Your photos and videos are never uploaded. '
    'MediaPipe itself may send Google usage/performance metrics '
    'about the detection API (never your images); TongCut cannot '
    'switch that off inside MediaPipe, so it blocks them where '
    'the platform allows: no network permission on Android, no '
    'network entitlement on macOS, and a dead-proxy block on '
    'desktop (Linux/Windows/macOS). On iPhone/iPad there is no '
    'equivalent block, so those metrics may be sent to Google '
    'when you use beauty.';
