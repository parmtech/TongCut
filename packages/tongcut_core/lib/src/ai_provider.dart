import 'canvas.dart';

/// AI capability hooks — interface only.
///
/// AI features are explicitly out of scope until Phase 5 (blueprint
/// section 2): no auto captions, TTS, AI cutout, auto reframe, or
/// generation ships now. These types exist so the caption track, the
/// background-removal slot, and the effect plugin API are shaped right
/// today and a provider can be plugged in later without redesigning
/// the UI. The only implementation in core is [DisabledAiProvider].
enum AiCapability {
  /// Speech-to-text into the caption track.
  autoCaptions,

  /// Text-to-speech voiceover.
  textToSpeech,

  /// AI background removal (chroma key covers this slot until then).
  backgroundRemoval,

  /// Auto-reframe a clip to another canvas ratio.
  autoReframe,
}

/// One caption cue: text shown over `[start, end]` on the timeline.
///
/// Shared by manual captions / SRT import-export today and by
/// [AiProvider.transcribe] later, so both paths produce identical data.
class CaptionCue {
  /// Creates a cue. [end] must be after [start].
  CaptionCue({
    required this.start,
    required this.end,
    required this.text,
  }) {
    if (start.isNegative) {
      throw ArgumentError.value(start, 'start', 'Must be >= 0');
    }
    if (end <= start) {
      throw ArgumentError('Caption cue end ($end) must be after start '
          '($start)');
    }
  }

  /// Timeline start of the cue.
  final Duration start;

  /// Timeline end of the cue.
  final Duration end;

  /// Caption text.
  final String text;

  /// Cue length.
  Duration get duration => end - start;

  @override
  bool operator ==(Object other) =>
      other is CaptionCue &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);

  @override
  String toString() =>
      'CaptionCue(${start.inMilliseconds}ms..${end.inMilliseconds}ms, '
      '"$text")';
}

/// Request to transcribe a media asset into caption cues.
class TranscriptionRequest {
  /// Creates a transcription request for [mediaId].
  const TranscriptionRequest({required this.mediaId, this.languageCode});

  /// Media asset to transcribe.
  final String mediaId;

  /// BCP-47 language hint (e.g. `pa`, `hi`, `en`), null = auto-detect.
  final String? languageCode;
}

/// Request to synthesize speech from text.
class TextToSpeechRequest {
  /// Creates a TTS request.
  const TextToSpeechRequest({
    required this.text,
    this.voiceId,
    this.languageCode,
  });

  /// Text to speak.
  final String text;

  /// Provider-specific voice id, if chosen.
  final String? voiceId;

  /// BCP-47 language hint.
  final String? languageCode;
}

/// Request to remove a clip's background (AI cutout slot).
class BackgroundRemovalRequest {
  /// Creates a background-removal request for [clipId].
  const BackgroundRemovalRequest({required this.clipId});

  /// Clip whose background should be removed.
  final String clipId;
}

/// Request to reframe a clip for a different canvas.
class ReframeRequest {
  /// Creates a reframe request.
  const ReframeRequest({required this.clipId, required this.targetCanvas});

  /// Clip to reframe.
  final String clipId;

  /// Canvas the clip must fit.
  final CanvasSettings targetCanvas;
}

/// Thrown when an AI capability is invoked but no provider offers it.
class AiUnavailableException implements Exception {
  /// Creates the exception for [capability].
  const AiUnavailableException(this.capability);

  /// The capability that is not available.
  final AiCapability capability;

  @override
  String toString() =>
      'AiUnavailableException: ${capability.name} is not available '
      '(AI features are not enabled in this build)';
}

/// The plug-in point for future AI features.
///
/// Implementations arrive in Phase 5; until then the app wires in
/// [DisabledAiProvider] and hides AI entry points based on
/// [capabilities]. Methods return futures because real providers will
/// do on-device inference or (opt-in) network work.
abstract interface class AiProvider {
  /// Stable provider id (e.g. `disabled`, later a model/vendor name).
  String get id;

  /// Capabilities this provider actually offers right now.
  Set<AiCapability> get capabilities;

  /// True when [capability] can be invoked.
  bool supports(AiCapability capability) => capabilities.contains(capability);

  /// Transcribes media into caption cues for the caption track.
  Future<List<CaptionCue>> transcribe(TranscriptionRequest request);

  /// Synthesizes speech; returns the id of the created media asset.
  Future<String> synthesizeSpeech(TextToSpeechRequest request);

  /// Removes a clip's background; returns a mask/alpha media asset id.
  Future<String> removeBackground(BackgroundRemovalRequest request);

  /// Computes a reframe for a clip; returns keyframe-ready crop data
  /// as a JSON-safe map (shape finalized with the Phase 5 provider).
  Future<Map<String, Object?>> reframe(ReframeRequest request);
}

/// The provider shipped today: offers nothing, fails loudly if called.
///
/// UI must check [AiProvider.supports] and hide AI actions; calling a
/// method anyway is a programming error surfaced as
/// [AiUnavailableException], never a silent no-op or fake result.
class DisabledAiProvider implements AiProvider {
  /// Creates the disabled provider.
  const DisabledAiProvider();

  @override
  String get id => 'disabled';

  @override
  Set<AiCapability> get capabilities => const {};

  @override
  bool supports(AiCapability capability) => false;

  @override
  Future<List<CaptionCue>> transcribe(TranscriptionRequest request) =>
      throw const AiUnavailableException(AiCapability.autoCaptions);

  @override
  Future<String> synthesizeSpeech(TextToSpeechRequest request) =>
      throw const AiUnavailableException(AiCapability.textToSpeech);

  @override
  Future<String> removeBackground(BackgroundRemovalRequest request) =>
      throw const AiUnavailableException(AiCapability.backgroundRemoval);

  @override
  Future<Map<String, Object?>> reframe(ReframeRequest request) =>
      throw const AiUnavailableException(AiCapability.autoReframe);
}
