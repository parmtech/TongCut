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
  summary: 'Beauty runs entirely on your device. Face landmarks are '
      'computed per frame and discarded; nothing is uploaded.',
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
