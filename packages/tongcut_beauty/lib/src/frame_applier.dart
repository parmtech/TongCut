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
///
/// Slice G accuracy hardening: anchor-geometry plausibility in
/// face selection (mirrored/collapsed detections skipped
/// labelled), lighting assessed on the largest selected face
/// (not whichever the detector listed first), and low-light /
/// overexposed frames scale makeup/reshape/hair strengths down
/// (labelled in notes, [BeautyFrameResult.strengthScale]) so
/// noisy dark landmarks do not blotch — skin smoothing and
/// portrait light keep full strength, they help in low light.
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
    this.strengthScale = 1.0,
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

  /// Slice G: factor applied to makeup/reshape/hair strengths
  /// for this frame's lighting (1.0 normal; <1 low-light /
  /// overexposed, labelled in [notes]).
  final double strengthScale;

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
  if (detectorUnavailableReason != null) {
    final quality = assessBeautyFrameQuality(image);
    final qualityNotes = [if (quality.label != null) quality.label!];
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
  // Slice G: anchor-geometry plausibility under the MediaPipe
  // topology these faces use.
  final selection = selectBeautyFaces(
    faces,
    topology: mediaPipeTopology(),
  );
  final usable = selection.selected;
  // Slice G: lighting is judged on the largest selected face
  // (selection order), not the detector's first listing — a
  // small background face must not label the subject low-light
  // or hide that the subject is.
  final quality = assessBeautyFrameQuality(
    image,
    face: usable.isEmpty ? null : usable.first,
  );
  final qualityNotes = [if (quality.label != null) quality.label!];
  final strengthScale = beautyLightingStrengthScale(quality);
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
  final effective = scaleBeautySettingsForLighting(settings, strengthScale);
  for (var i = 0; i < usable.length; i++) {
    // Portrait light is frame-wide: apply it once (first face),
    // not once per face.
    final s = i == 0
        ? effective
        : BeautySettings(
            strengths: {
              for (final e in effective.strengths.entries)
                if (e.key != BeautyParameter.portraitLight) e.key: e.value,
            },
            colours: effective.colours,
            portraitLightStyle: effective.portraitLightStyle,
            blushStyle: effective.blushStyle,
            lensStyle: effective.lensStyle,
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
      if (strengthScale < 1)
        'Makeup/reshape strength reduced to '
            '${(strengthScale * 100).round()}% for this '
            '${quality.lighting == BeautyFrameLighting.lowLight ? 'low-light' : 'overexposed'} '
            'frame; skin smoothing unchanged.',
      ...selection.notes,
      ...qualityNotes,
      ...notes,
    ],
    facesSkipped: selection.skippedTotal,
    lighting: quality.lighting,
    strengthScale: strengthScale,
  );
}

/// Slice G: makeup/reshape/hair strength factor for a frame's
/// lighting. Normal light is 1.0; low light scales down with
/// darkness (0.45 floor, 0.80 at the low-light threshold) and
/// overexposure is a flat 0.70, because landmark noise and
/// blown skin make full-strength tint/warp blotch. Pure and
/// deterministic; synthetic-fixture tested, real-face effect
/// NOT RUN.
double beautyLightingStrengthScale(BeautyFrameQuality quality) =>
    switch (quality.lighting) {
      BeautyFrameLighting.normal => 1.0,
      BeautyFrameLighting.overexposed => 0.70,
      BeautyFrameLighting.lowLight =>
        (0.45 + quality.meanLuma * 1.9).clamp(0.45, 0.80).toDouble(),
    };

/// [settings] with makeup/reshape/hair strengths scaled by
/// [scale] (rounded, clamped 0..100). Skin and portrait-light
/// strengths are untouched. Identity at scale 1.
BeautySettings scaleBeautySettingsForLighting(
  BeautySettings settings,
  double scale,
) {
  if (scale >= 1) return settings;
  const scaledCategories = {
    BeautyCategory.faceReshape,
    BeautyCategory.makeup,
    BeautyCategory.hair,
  };
  return BeautySettings(
    strengths: {
      for (final e in settings.strengths.entries)
        e.key: scaledCategories.contains(e.key.category)
            ? (e.value * scale).round().clamp(0, 100)
            : e.value,
    },
    colours: settings.colours,
    portraitLightStyle: settings.portraitLightStyle,
    blushStyle: settings.blushStyle,
    lensStyle: settings.lensStyle,
  );
}
