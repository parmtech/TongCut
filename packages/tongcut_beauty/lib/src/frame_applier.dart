/// Applying beauty settings to a real frame (slice 18).
///
/// One code path for clip preview, photo preview/export and video
/// export pre-render, so preview = export by construction: detect
/// faces on the frame, run the existing CPU reference pipeline
/// ([BeautyPipeline.applyCpu]) per detected face with the MediaPipe
/// 478-point topology, and report exactly what happened. Detection
/// failure (no face, low confidence, detector unavailable) is a
/// labelled no-op for the landmark-driven passes — never a silent
/// distortion and never synthetic landmarks on a real frame.
/// Frame-wide portrait light still applies without a face, exactly
/// as [BeautyPipeline.plan] documents.
library;

import 'beauty_params.dart';
import 'frame_quality.dart';
import 'landmarks.dart';
import 'mediapipe_adapter.dart';
import 'pipeline.dart';

/// What happened when beauty was applied to one frame.
enum BeautyApplyOutcome {
  /// Settings were identity; frame returned unchanged.
  identity,

  /// At least one usable face was detected and landmark passes ran.
  appliedToFaces,

  /// No usable face: landmark passes skipped (labelled), only
  /// frame-wide portrait light may have changed pixels.
  noUsableFace,

  /// Detector unavailable on this platform/build: landmark passes
  /// skipped (labelled), settings stay saved-not-applied.
  detectorUnavailable,
}

/// Result of applying beauty to one frame.
class BeautyFrameResult {
  const BeautyFrameResult({
    required this.image,
    required this.outcome,
    required this.facesDetected,
    required this.facesApplied,
    required this.notes,
    this.facesSkipped = 0,
    this.lighting = BeautyFrameLighting.normal,
  });

  final RgbaImage image;
  final BeautyApplyOutcome outcome;

  /// Faces the detector returned (0 when unavailable/identity).
  final int facesDetected;

  /// Faces at/above [minFaceConfidence] that passes ran on.
  final int facesApplied;

  /// Human-readable honest labels (no face, unavailable reason,
  /// body-reshape no-op, ...). Empty only for identity/applied.
  final List<String> notes;

  /// Detected faces beauty did not run on (low confidence, tiny,
  /// duplicate, invalid, or over the per-frame cap). Slice C.
  final int facesSkipped;

  /// Lighting classification of the frame/face region. Slice C:
  /// low-light / overexposed frames are labelled in [notes].
  final BeautyFrameLighting lighting;

  bool get landmarkPassesApplied =>
      outcome == BeautyApplyOutcome.appliedToFaces;
}

/// Applies [settings] to [image] given already-detected [faces]
/// (MediaPipe topology). Pure and deterministic: the same inputs
/// give byte-identical output, which the preview/export parity
/// test relies on.
BeautyFrameResult applyBeautyToFrame(
  RgbaImage image,
  BeautySettings settings, {
  required List<FaceLandmarkSet> faces,
  String? detectorUnavailableReason,
}) {
  if (settings.isIdentity) {
    return BeautyFrameResult(
      image: image.copy(),
      outcome: BeautyApplyOutcome.identity,
      facesDetected: faces.length,
      facesApplied: 0,
      notes: const [],
    );
  }
  final notes = <String>[];
  final bodyActive = BeautyParameter.inCategory(BeautyCategory.bodyReshape)
      .any((p) => settings.strengthOf(p) > 0);
  if (bodyActive) {
    // CPU reference has no body segmentation; stated, not faked.
    notes.add(
      'Body reshape is not rendered yet (no body segmentation); '
      'face/skin/makeup passes still apply.',
    );
  }
  final quality = assessBeautyFrameQuality(
    image,
    face: faces.isEmpty ? null : faces.first,
  );
  final qualityNotes = [if (quality.label != null) quality.label!];
  if (detectorUnavailableReason != null) {
    final out = const BeautyPipeline().applyCpu(image, settings);
    return BeautyFrameResult(
      image: out,
      outcome: BeautyApplyOutcome.detectorUnavailable,
      facesDetected: 0,
      facesApplied: 0,
      notes: [
        'Face detection unavailable on this device '
            '($detectorUnavailableReason); beauty is saved but '
            'landmark passes are not applied.',
        ...qualityNotes,
        ...notes,
      ],
      lighting: quality.lighting,
    );
  }
  // Slice C: sanitise detector output (multi-face cap, duplicates,
  // tiny/invalid/low-confidence) with counted, labelled skips.
  final selection = selectBeautyFaces(faces);
  final usable = selection.selected;
  if (usable.isEmpty) {
    final out = const BeautyPipeline().applyCpu(image, settings);
    return BeautyFrameResult(
      image: out,
      outcome: BeautyApplyOutcome.noUsableFace,
      facesDetected: faces.length,
      facesApplied: 0,
      notes: [
        faces.isEmpty
            ? 'No face detected in this frame; beauty landmark '
                  'passes skipped, frame unchanged by them.'
            : 'No usable face (confidence below $minFaceConfidence, '
                  'too small, or invalid); beauty landmark passes '
                  'skipped.',
        ...selection.notes,
        ...qualityNotes,
        ...notes,
      ],
      facesSkipped: selection.skippedTotal,
      lighting: quality.lighting,
    );
  }
  var work = image;
  final topology = mediaPipeTopology();
  for (var i = 0; i < usable.length; i++) {
    // Portrait light is frame-wide: apply it once (first face),
    // not once per face.
    final s = i == 0
        ? settings
        : BeautySettings(
            strengths: {
              for (final e in settings.strengths.entries)
                if (e.key != BeautyParameter.portraitLight) e.key: e.value,
            },
            colours: settings.colours,
            portraitLightStyle: settings.portraitLightStyle,
            blushStyle: settings.blushStyle,
            lensStyle: settings.lensStyle,
          );
    work = const BeautyPipeline().applyCpu(
      work,
      s,
      face: usable[i],
      topology: topology,
    );
  }
  return BeautyFrameResult(
    image: work,
    outcome: BeautyApplyOutcome.appliedToFaces,
    facesDetected: faces.length,
    facesApplied: usable.length,
    notes: [
      if (usable.length > 1)
        'Beauty applied to ${usable.length} faces in this frame.',
      ...selection.notes,
      ...qualityNotes,
      ...notes,
    ],
    facesSkipped: selection.skippedTotal,
    lighting: quality.lighting,
  );
}
