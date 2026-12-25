/// Motion-tracking model: track points over time, interpolation,
/// confidence, manual keyframe correction, and attaching a layer
/// transform to a track.
///
/// The tracker itself (template matching / optical flow / ML) is
/// platform-layer code and NOT in this package. This is the model its
/// output lands in, plus everything the editor needs around it:
/// evaluating a pose at any time, seeing where confidence collapsed,
/// letting the user correct drift with keyframes that survive a
/// re-track, and turning a pose into a layer placement.
///
/// Positions are normalized frame coordinates (see geometry.dart).
/// NOT RUN / not claimed: tracking quality on real device footage.
library;

import 'dart:math' as math;

import 'geometry.dart';

/// Where a track sample came from.
enum TrackSampleSource {
  /// Produced by the automatic tracker.
  automatic,

  /// Placed/corrected by the user.
  manual,

  /// Automatic sample with a manual correction baked in
  /// (see [MotionTrack.bakeCorrections]).
  corrected,
}

/// One tracked pose at one instant.
class TrackSample {
  const TrackSample({
    required this.time,
    required this.position,
    this.scale = 1,
    this.rotationRad = 0,
    this.confidence = 1,
    this.source = TrackSampleSource.automatic,
  }) : assert(confidence >= 0 && confidence <= 1);

  final Duration time;

  /// Normalized position of the tracked feature.
  final Vec2 position;

  /// Feature scale relative to its size at track start (1 = same).
  /// From a 2-point track this is the point-pair distance ratio.
  final double scale;

  /// Feature rotation relative to track start, radians.
  final double rotationRad;

  /// Tracker confidence in [0, 1]. 1 = certain, 0 = lost.
  final double confidence;

  final TrackSampleSource source;

  TrackSample copyWith({
    Vec2? position,
    double? scale,
    double? rotationRad,
    double? confidence,
    TrackSampleSource? source,
  }) {
    return TrackSample(
      time: time,
      position: position ?? this.position,
      scale: scale ?? this.scale,
      rotationRad: rotationRad ?? this.rotationRad,
      confidence: confidence ?? this.confidence,
      source: source ?? this.source,
    );
  }

  Map<String, Object?> toJson() => {
        'timeMicros': time.inMicroseconds,
        'position': position.toJson(),
        'scale': scale,
        'rotationRad': rotationRad,
        'confidence': confidence,
        'source': source.name,
      };

  static TrackSample fromJson(Map<String, Object?> json) => TrackSample(
        time: Duration(microseconds: json['timeMicros']! as int),
        position:
            Vec2.fromJson((json['position']! as Map).cast<String, Object?>()),
        scale: (json['scale']! as num).toDouble(),
        rotationRad: (json['rotationRad']! as num).toDouble(),
        confidence: (json['confidence']! as num).toDouble(),
        source: TrackSampleSource.values.byName(json['source']! as String),
      );
}

/// How poses are interpolated between samples.
enum TrackInterpolation {
  /// Straight lines between samples. Predictable; visible corners
  /// at sparse keyframes.
  linear,

  /// Catmull-Rom spline through samples (position only; scale,
  /// rotation, confidence stay linear/geometric). Smoother paths for
  /// sparse manual keyframes; can overshoot on abrupt direction
  /// changes.
  catmullRom,

  /// Hold each sample until the next (step). For stop-motion-style
  /// attachment or debugging raw tracker output.
  hold,
}

/// A pose evaluated at an arbitrary time.
class TrackPose {
  const TrackPose({
    required this.position,
    required this.scale,
    required this.rotationRad,
    required this.confidence,
    required this.isExtrapolated,
  });

  final Vec2 position;
  final double scale;
  final double rotationRad;
  final double confidence;

  /// True when [MotionTrack.evaluate] was asked for a time outside
  /// the sampled range and clamped to the nearest end sample.
  final bool isExtrapolated;

  SimilarityTransform get transform => SimilarityTransform(
        translation: position,
        scale: scale,
        rotationRad: rotationRad,
      );
}

/// A user correction keyframe: an offset applied on top of the
/// automatic track. Corrections are stored separately from samples so
/// re-running the tracker does not destroy the user's fixes — the
/// new automatic track simply gets the same offsets re-applied.
///
/// Between correction keyframes the offset interpolates linearly;
/// outside their range the nearest offset is held (a single correction
/// therefore shifts the whole track, which is the usual intent when
/// fixing constant drift; add a zero-offset keyframe to localize it).
class CorrectionKeyframe {
  const CorrectionKeyframe({
    required this.time,
    this.offset = Vec2.zero,
    this.scaleFactor = 1,
    this.rotationOffsetRad = 0,
  });

  final Duration time;

  /// Normalized position offset added to the tracked position.
  final Vec2 offset;

  /// Multiplied into the tracked scale.
  final double scaleFactor;

  /// Added to the tracked rotation.
  final double rotationOffsetRad;

  Map<String, Object?> toJson() => {
        'timeMicros': time.inMicroseconds,
        'offset': offset.toJson(),
        'scaleFactor': scaleFactor,
        'rotationOffsetRad': rotationOffsetRad,
      };

  static CorrectionKeyframe fromJson(Map<String, Object?> json) =>
      CorrectionKeyframe(
        time: Duration(microseconds: json['timeMicros']! as int),
        offset: Vec2.fromJson((json['offset']! as Map).cast<String, Object?>()),
        scaleFactor: (json['scaleFactor']! as num).toDouble(),
        rotationOffsetRad: (json['rotationOffsetRad']! as num).toDouble(),
      );
}

/// A contiguous span where tracker confidence stayed below a
/// threshold — the UI should flag these for manual correction or
/// re-tracking rather than silently attaching a layer to garbage.
class LowConfidenceSpan {
  const LowConfidenceSpan({
    required this.start,
    required this.end,
    required this.minConfidence,
  });

  final Duration start;
  final Duration end;
  final double minConfidence;

  Duration get duration => end - start;
}

/// An immutable motion track: sorted samples + correction keyframes.
class MotionTrack {
  MotionTrack({
    required List<TrackSample> samples,
    List<CorrectionKeyframe> corrections = const [],
    this.interpolation = TrackInterpolation.linear,
  })  : samples = List.unmodifiable(_sortedSamples(samples)),
        corrections = List.unmodifiable(_sortedCorrections(corrections));

  final List<TrackSample> samples;
  final List<CorrectionKeyframe> corrections;
  final TrackInterpolation interpolation;

  static List<TrackSample> _sortedSamples(List<TrackSample> input) {
    if (input.isEmpty) {
      throw ArgumentError('a motion track needs at least one sample');
    }
    final sorted = List.of(input)..sort((a, b) => a.time.compareTo(b.time));
    for (var i = 1; i < sorted.length; i++) {
      if (sorted[i].time == sorted[i - 1].time) {
        throw ArgumentError(
          'duplicate sample time ${sorted[i].time}; merge or drop one',
        );
      }
      if (sorted[i].confidence < 0 || sorted[i].confidence > 1) {
        throw ArgumentError('confidence must be in [0, 1]');
      }
    }
    return sorted;
  }

  static List<CorrectionKeyframe> _sortedCorrections(
    List<CorrectionKeyframe> input,
  ) {
    final sorted = List.of(input)..sort((a, b) => a.time.compareTo(b.time));
    for (var i = 1; i < sorted.length; i++) {
      if (sorted[i].time == sorted[i - 1].time) {
        throw ArgumentError('duplicate correction time ${sorted[i].time}');
      }
    }
    return sorted;
  }

  Duration get startTime => samples.first.time;
  Duration get endTime => samples.last.time;
  Duration get duration => endTime - startTime;

  double get meanConfidence =>
      samples.fold(0.0, (sum, s) => sum + s.confidence) / samples.length;

  double get minConfidence => samples.map((s) => s.confidence).reduce(math.min);

  /// Evaluates the (corrected) pose at [time]. Times outside the
  /// sampled range clamp to the end samples and are flagged
  /// [TrackPose.isExtrapolated] — the layer holds still rather than
  /// flying off along an extrapolated velocity.
  TrackPose evaluate(Duration time) {
    final raw = _evaluateRaw(time);
    if (corrections.isEmpty) return raw;
    final correction = _correctionAt(time);
    return TrackPose(
      position: raw.position + correction.offset,
      scale: raw.scale * correction.scaleFactor,
      rotationRad: raw.rotationRad + correction.rotationOffsetRad,
      confidence: raw.confidence,
      isExtrapolated: raw.isExtrapolated,
    );
  }

  TrackPose _evaluateRaw(Duration time) {
    if (time <= startTime) return _poseOf(samples.first, time < startTime);
    if (time >= endTime) return _poseOf(samples.last, time > endTime);

    final index = _segmentIndex(time);
    final a = samples[index];
    final b = samples[index + 1];
    final spanMicros = (b.time - a.time).inMicroseconds;
    final t = (time - a.time).inMicroseconds / spanMicros;

    final Vec2 position;
    switch (interpolation) {
      case TrackInterpolation.hold:
        position = a.position;
      case TrackInterpolation.linear:
        position = a.position.lerpTo(b.position, t);
      case TrackInterpolation.catmullRom:
        final p0 = samples[math.max(0, index - 1)].position;
        final p3 = samples[math.min(samples.length - 1, index + 2)].position;
        position = _catmullRom(p0, a.position, b.position, p3, t);
    }
    final holdT = interpolation == TrackInterpolation.hold ? 0.0 : t;
    return TrackPose(
      position: position,
      scale: math.exp(
        math.log(a.scale) + (math.log(b.scale) - math.log(a.scale)) * holdT,
      ),
      rotationRad: a.rotationRad +
          shortestAngleDelta(a.rotationRad, b.rotationRad) * holdT,
      confidence: a.confidence + (b.confidence - a.confidence) * holdT,
      isExtrapolated: false,
    );
  }

  TrackPose _poseOf(TrackSample sample, bool extrapolated) => TrackPose(
        position: sample.position,
        scale: sample.scale,
        rotationRad: sample.rotationRad,
        confidence: sample.confidence,
        isExtrapolated: extrapolated,
      );

  int _segmentIndex(Duration time) {
    var lo = 0;
    var hi = samples.length - 1;
    while (lo < hi - 1) {
      final mid = (lo + hi) ~/ 2;
      if (samples[mid].time <= time) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static Vec2 _catmullRom(Vec2 p0, Vec2 p1, Vec2 p2, Vec2 p3, double t) {
    final t2 = t * t;
    final t3 = t2 * t;
    double axis(double a, double b, double c, double d) =>
        0.5 *
        ((2 * b) +
            (-a + c) * t +
            (2 * a - 5 * b + 4 * c - d) * t2 +
            (-a + 3 * b - 3 * c + d) * t3);
    return Vec2(
      axis(p0.x, p1.x, p2.x, p3.x),
      axis(p0.y, p1.y, p2.y, p3.y),
    );
  }

  CorrectionKeyframe _correctionAt(Duration time) {
    if (time <= corrections.first.time) return corrections.first;
    if (time >= corrections.last.time) return corrections.last;
    var index = 0;
    while (corrections[index + 1].time < time) {
      index++;
    }
    final a = corrections[index];
    final b = corrections[index + 1];
    final t = (time - a.time).inMicroseconds / (b.time - a.time).inMicroseconds;
    return CorrectionKeyframe(
      time: time,
      offset: a.offset.lerpTo(b.offset, t),
      scaleFactor: math.exp(
        math.log(a.scaleFactor) +
            (math.log(b.scaleFactor) - math.log(a.scaleFactor)) * t,
      ),
      rotationOffsetRad:
          a.rotationOffsetRad + (b.rotationOffsetRad - a.rotationOffsetRad) * t,
    );
  }

  /// Returns a new track with [correction] added (replacing any
  /// existing correction at the same time).
  MotionTrack withCorrection(CorrectionKeyframe correction) {
    return MotionTrack(
      samples: samples,
      corrections: [
        for (final c in corrections)
          if (c.time != correction.time) c,
        correction,
      ],
      interpolation: interpolation,
    );
  }

  /// Convenience for the common UI gesture: the user drags the
  /// tracked point to [desiredPosition] at [time]; the stored
  /// correction is whatever offset makes the evaluated pose land
  /// there (accounting for corrections already present).
  MotionTrack withManualPosition(Duration time, Vec2 desiredPosition) {
    final current = evaluate(time).position;
    final existing =
        corrections.isEmpty ? Vec2.zero : _correctionAt(time).offset;
    return withCorrection(
      CorrectionKeyframe(
        time: time,
        offset: existing + (desiredPosition - current),
      ),
    );
  }

  /// Bakes corrections into samples (source becomes
  /// [TrackSampleSource.corrected] where an offset applied) and
  /// clears the correction list. For export / hand-off; the editor
  /// should normally keep corrections separate so re-tracking works.
  MotionTrack bakeCorrections() {
    if (corrections.isEmpty) return this;
    return MotionTrack(
      samples: [
        for (final sample in samples)
          () {
            final pose = evaluate(sample.time);
            final moved = pose.position != sample.position ||
                pose.scale != sample.scale ||
                pose.rotationRad != sample.rotationRad;
            return sample.copyWith(
              position: pose.position,
              scale: pose.scale,
              rotationRad: pose.rotationRad,
              source: moved ? TrackSampleSource.corrected : sample.source,
            );
          }(),
      ],
      interpolation: interpolation,
    );
  }

  /// Spans where confidence < [threshold] (default 0.5), merging
  /// adjacent low samples. A single low sample yields a zero-length
  /// span at its time.
  List<LowConfidenceSpan> lowConfidenceSpans({double threshold = 0.5}) {
    final spans = <LowConfidenceSpan>[];
    Duration? spanStart;
    var spanMin = 1.0;
    for (var i = 0; i < samples.length; i++) {
      final sample = samples[i];
      if (sample.confidence < threshold) {
        spanStart ??= sample.time;
        spanMin = math.min(spanMin, sample.confidence);
        if (i == samples.length - 1) {
          spans.add(
            LowConfidenceSpan(
              start: spanStart,
              end: sample.time,
              minConfidence: spanMin,
            ),
          );
        }
      } else if (spanStart != null) {
        spans.add(
          LowConfidenceSpan(
            start: spanStart,
            end: samples[i - 1].time,
            minConfidence: spanMin,
          ),
        );
        spanStart = null;
        spanMin = 1;
      }
    }
    return spans;
  }

  /// Smoothed copy: positions moving-averaged over ±[window]/2.
  /// Manual/corrected samples are anchors and are not moved (the
  /// user's placement wins over smoothing); their neighbours still
  /// average toward them. Confidence/scale/rotation are untouched.
  MotionTrack smoothed(Duration window) {
    if (window <= Duration.zero) {
      throw ArgumentError('window must be > 0');
    }
    final halfMicros = window.inMicroseconds ~/ 2;
    final result = <TrackSample>[];
    for (var i = 0; i < samples.length; i++) {
      final sample = samples[i];
      if (sample.source != TrackSampleSource.automatic) {
        result.add(sample);
        continue;
      }
      var sum = Vec2.zero;
      var count = 0;
      for (final other in samples) {
        if ((other.time - sample.time).inMicroseconds.abs() <= halfMicros) {
          sum += other.position;
          count++;
        }
      }
      result.add(sample.copyWith(position: sum / count.toDouble()));
    }
    return MotionTrack(
      samples: result,
      corrections: corrections,
      interpolation: interpolation,
    );
  }

  /// Builds a track from two point tracks (e.g. two corners of a
  /// sign): position = midpoint, scale = pair-distance ratio vs the
  /// first frame, rotation = pair-angle change vs the first frame,
  /// confidence = min of the two. Both tracks must share sample
  /// times (the platform tracker emits them frame-aligned).
  static MotionTrack fromPointPair(MotionTrack a, MotionTrack b) {
    if (a.samples.length != b.samples.length) {
      throw ArgumentError('point-pair tracks must have equal sample counts');
    }
    final refA = a.samples.first.position;
    final refB = b.samples.first.position;
    final refDelta = refB - refA;
    if (refDelta.length == 0) {
      throw ArgumentError('reference points coincide; scale undefined');
    }
    final samples = <TrackSample>[];
    for (var i = 0; i < a.samples.length; i++) {
      final sa = a.samples[i];
      final sb = b.samples[i];
      if (sa.time != sb.time) {
        throw ArgumentError('point-pair sample times must align (index $i)');
      }
      final delta = sb.position - sa.position;
      samples.add(
        TrackSample(
          time: sa.time,
          position: (sa.position + sb.position) / 2,
          scale: delta.length / refDelta.length,
          rotationRad: shortestAngleDelta(refDelta.angleRad, delta.angleRad),
          confidence: math.min(sa.confidence, sb.confidence),
        ),
      );
    }
    return MotionTrack(samples: samples, interpolation: a.interpolation);
  }

  Map<String, Object?> toJson() => {
        'interpolation': interpolation.name,
        'samples': [for (final s in samples) s.toJson()],
        'corrections': [for (final c in corrections) c.toJson()],
      };

  static MotionTrack fromJson(Map<String, Object?> json) => MotionTrack(
        interpolation:
            TrackInterpolation.values.byName(json['interpolation']! as String),
        samples: [
          for (final s in json['samples']! as List)
            TrackSample.fromJson((s as Map).cast<String, Object?>()),
        ],
        corrections: [
          for (final c in json['corrections']! as List)
            CorrectionKeyframe.fromJson((c as Map).cast<String, Object?>()),
        ],
      );
}

/// How an attached layer follows a track.
class AttachSettings {
  const AttachSettings({
    this.offset = Vec2.zero,
    this.followScale = true,
    this.followRotation = true,
    this.baseScale = 1,
    this.baseRotationRad = 0,
  });

  /// Normalized offset from the tracked point to the layer centre,
  /// expressed in the tracked feature's rotated frame when
  /// [followRotation] is on (so the layer orbits correctly), else in
  /// frame space.
  final Vec2 offset;

  final bool followScale;
  final bool followRotation;

  /// Layer's own scale/rotation, multiplied/added with the track's.
  final double baseScale;
  final double baseRotationRad;
}

/// Where an attached layer goes at one instant, in frame pixels.
class LayerPlacement {
  const LayerPlacement({
    required this.centerPx,
    required this.scale,
    required this.rotationRad,
    required this.trackConfidence,
    required this.isExtrapolated,
  });

  final Vec2 centerPx;

  /// Total scale (base × track, or base only if not following).
  final double scale;
  final double rotationRad;

  /// Passed through so the UI can dim/flag the layer where the track
  /// is unreliable instead of pretending the attachment is exact.
  final double trackConfidence;
  final bool isExtrapolated;
}

/// Evaluates the placement of a layer attached to [track] at [time]
/// for a [frameWidth]×[frameHeight] frame.
LayerPlacement attachedLayerPlacement({
  required MotionTrack track,
  required Duration time,
  required int frameWidth,
  required int frameHeight,
  AttachSettings settings = const AttachSettings(),
}) {
  final pose = track.evaluate(time);
  final rotation = settings.baseRotationRad +
      (settings.followRotation ? pose.rotationRad : 0);
  final offset = settings.followRotation
      ? settings.offset.rotated(pose.rotationRad)
      : settings.offset;
  final centerNormalized = pose.position + offset;
  return LayerPlacement(
    centerPx: centerNormalized.toPixels(
      frameWidth.toDouble(),
      frameHeight.toDouble(),
    ),
    scale: settings.baseScale * (settings.followScale ? pose.scale : 1),
    rotationRad: rotation,
    trackConfidence: pose.confidence,
    isExtrapolated: pose.isExtrapolated,
  );
}
