/// FFmpeg `xfade` / `acrossfade` filter-graph builder for transitions.
///
/// Honesty rules, same as the S9 text builder: anything xfade cannot
/// represent (spin, zoom-out, softness, intensity, custom easing) is
/// either an [UnsupportedError] or an explicit warning on the returned
/// plan — never silently dropped. Filter strings are single argv
/// elements for `-filter_complex`, not shell-quoted.
library;

import 'bezier.dart';
import 'transition.dart';

/// Result of building one transition (or a chain): the filter-graph
/// fragment plus everything the caller must know about fidelity.
class FfmpegTransitionPlan {
  const FfmpegTransitionPlan({
    required this.filterComplex,
    required this.warnings,
    required this.totalDurationSeconds,
    required this.offsetsSeconds,
  });

  /// Semicolon-joined filter chains for `-filter_complex`.
  final String filterComplex;

  /// Fidelity losses vs the preview (empty = exact).
  final List<String> warnings;

  /// Duration of the combined output stream in seconds.
  final double totalDurationSeconds;

  /// xfade offset of each transition, in order.
  final List<double> offsetsSeconds;

  bool get isExact => warnings.isEmpty;
}

final RegExp _labelPattern = RegExp(r'^[A-Za-z0-9_]+(:[A-Za-z0-9_]+)?$');

String _checkLabel(String label, String name) {
  if (!_labelPattern.hasMatch(label)) {
    throw ArgumentError.value(
      label,
      name,
      'filter label must be alphanumeric/underscore (optionally stream-'
      'qualified like 0:v)',
    );
  }
  return label;
}

/// Seconds formatted for ffmpeg: up to microsecond precision, no
/// trailing zeros, never scientific notation.
String formatFfmpegSeconds(double seconds) {
  if (!seconds.isFinite || seconds < 0) {
    throw ArgumentError.value(seconds, 'seconds', 'must be finite and >= 0');
  }
  var text = seconds.toStringAsFixed(6);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text.isEmpty ? '0' : text;
}

String _resolveXfadeName(
  TransitionInstance transition, {
  required bool allowFallback,
  required List<String> warnings,
}) {
  final direct = transition.xfadeName;
  if (direct != null) return direct;
  if (!allowFallback) {
    throw UnsupportedError(
      '${transition.kind.name} (${transition.direction.name}) has no '
      'FFmpeg xfade equivalent; pass allowFallback: true to export with '
      'a dissolve/fade substitute, or render this transition in the '
      'GPU pipeline',
    );
  }
  final fallback = transition.kind == TransitionKind.spin ? 'dissolve' : 'fade';
  warnings.add(
    '${transition.kind.name} (${transition.direction.name}) has no xfade '
    'equivalent; exported as $fallback — preview and export will differ',
  );
  return fallback;
}

void _collectParameterWarnings(
  TransitionInstance transition,
  List<String> warnings,
) {
  if (transition.softness > 0) {
    warnings.add(
      'softness ${transition.softness} is preview-only; xfade edges are hard',
    );
  }
  if (transition.intensity != 1) {
    warnings.add(
      'intensity ${transition.intensity} is preview-only; xfade uses '
      'its fixed strength',
    );
  }
  if (transition.easing != CubicBezierEasing.linear) {
    warnings.add(
      'custom easing ${transition.easing} is preview-only; xfade '
      'progresses linearly',
    );
  }
}

/// Builds one `[first][second]xfade=...[output]` chain.
///
/// [offsetSeconds] is where the transition starts relative to the first
/// input stream (xfade semantics). [firstClipDurationSeconds], when
/// given, validates that the transition fits inside the first clip.
FfmpegTransitionPlan buildXfadeFilter({
  required String firstLabel,
  required String secondLabel,
  required String outputLabel,
  required TransitionInstance transition,
  required double offsetSeconds,
  double? firstClipDurationSeconds,
  bool allowFallback = false,
}) {
  _checkLabel(firstLabel, 'firstLabel');
  _checkLabel(secondLabel, 'secondLabel');
  _checkLabel(outputLabel, 'outputLabel');
  if (!offsetSeconds.isFinite || offsetSeconds < 0) {
    throw ArgumentError.value(
      offsetSeconds,
      'offsetSeconds',
      'must be finite and >= 0',
    );
  }
  if (firstClipDurationSeconds != null) {
    if (!firstClipDurationSeconds.isFinite || firstClipDurationSeconds <= 0) {
      throw ArgumentError.value(
        firstClipDurationSeconds,
        'firstClipDurationSeconds',
        'must be finite and > 0',
      );
    }
    if (offsetSeconds + transition.durationSeconds >
        firstClipDurationSeconds + 1e-9) {
      throw ArgumentError(
        'transition ends at ${offsetSeconds + transition.durationSeconds}s '
        'but first clip is only ${firstClipDurationSeconds}s',
      );
    }
  }
  final warnings = <String>[];
  final name = _resolveXfadeName(
    transition,
    allowFallback: allowFallback,
    warnings: warnings,
  );
  _collectParameterWarnings(transition, warnings);
  final filter =
      '[$firstLabel][$secondLabel]xfade=transition=$name'
      ':duration=${formatFfmpegSeconds(transition.durationSeconds)}'
      ':offset=${formatFfmpegSeconds(offsetSeconds)}[$outputLabel]';
  return FfmpegTransitionPlan(
    filterComplex: filter,
    warnings: List<String>.unmodifiable(warnings),
    totalDurationSeconds: offsetSeconds + transition.durationSeconds,
    offsetsSeconds: <double>[offsetSeconds],
  );
}

/// Builds one `[first][second]acrossfade=...[output]` chain.
/// acrossfade overlaps the end of the first stream with the start of
/// the second, matching xfade timing when durations agree.
String buildAcrossfadeFilter({
  required String firstLabel,
  required String secondLabel,
  required String outputLabel,
  required double durationSeconds,
  AudioFadeCurve curve = AudioFadeCurve.tri,
}) {
  _checkLabel(firstLabel, 'firstLabel');
  _checkLabel(secondLabel, 'secondLabel');
  _checkLabel(outputLabel, 'outputLabel');
  if (!durationSeconds.isFinite || durationSeconds <= 0) {
    throw ArgumentError.value(
      durationSeconds,
      'durationSeconds',
      'must be finite and > 0',
    );
  }
  return '[$firstLabel][$secondLabel]acrossfade'
      '=d=${formatFfmpegSeconds(durationSeconds)}'
      ':c1=${curve.name}:c2=${curve.name}[$outputLabel]';
}

/// Plans a whole timeline of clips joined by transitions.
///
/// [clipDurationsSeconds] has N entries; [transitions] has N-1 (the
/// transition after clip i). Offsets follow xfade chaining: each xfade
/// consumes the accumulated stream, so transition i starts at
/// `(sum of clip durations up to i) - (sum of transition durations up
/// to i)`. Total output = sum(clips) - sum(transitions).
///
/// Video inputs are labelled `0:v`, `1:v`, … and the joined output
/// [videoOutputLabel]; with [includeAudio], audio inputs `0:a`, `1:a`, …
/// are joined with acrossfade wherever the transition enables it
/// (otherwise plain `concat`-free butt joint via `acrossfade` with the
/// shortest curve is *not* faked — a disabled audio crossfade falls back
/// to `concat=n=2:v=0:a=1` for that joint and warns, because butt-joining
/// inside a filter graph needs concat).
FfmpegTransitionPlan planTransitionChain({
  required List<double> clipDurationsSeconds,
  required List<TransitionInstance> transitions,
  String videoOutputLabel = 'vout',
  String audioOutputLabel = 'aout',
  bool includeAudio = true,
  bool allowFallback = false,
}) {
  if (clipDurationsSeconds.length < 2) {
    throw ArgumentError('need at least two clips to transition between');
  }
  if (transitions.length != clipDurationsSeconds.length - 1) {
    throw ArgumentError(
      'expected ${clipDurationsSeconds.length - 1} transitions for '
      '${clipDurationsSeconds.length} clips, got ${transitions.length}',
    );
  }
  for (var i = 0; i < clipDurationsSeconds.length; i++) {
    final duration = clipDurationsSeconds[i];
    if (!duration.isFinite || duration <= 0) {
      throw ArgumentError.value(
        duration,
        'clipDurationsSeconds[$i]',
        'must be finite and > 0',
      );
    }
  }
  _checkLabel(videoOutputLabel, 'videoOutputLabel');
  _checkLabel(audioOutputLabel, 'audioOutputLabel');

  final warnings = <String>[];
  final chains = <String>[];
  final offsets = <double>[];

  var accumulated = clipDurationsSeconds.first;
  var videoLabel = '0:v';
  var audioLabel = '0:a';
  for (var i = 0; i < transitions.length; i++) {
    final transition = transitions[i];
    final nextClipDuration = clipDurationsSeconds[i + 1];
    if (transition.durationSeconds > clipDurationsSeconds[i] + 1e-9 ||
        transition.durationSeconds > nextClipDuration + 1e-9) {
      throw ArgumentError(
        'transition $i (${transition.durationSeconds}s) is longer than '
        'an adjacent clip (${clipDurationsSeconds[i]}s / '
        '${nextClipDuration}s)',
      );
    }
    final offset = accumulated - transition.durationSeconds;
    if (offset < -1e-9) {
      throw ArgumentError(
        'transition $i does not fit: accumulated stream is '
        '${accumulated}s, transition is ${transition.durationSeconds}s',
      );
    }
    offsets.add(offset < 0 ? 0 : offset);
    final isLast = i == transitions.length - 1;
    final nextVideoLabel = isLast ? videoOutputLabel : 'vx${i + 1}';
    final plan = buildXfadeFilter(
      firstLabel: videoLabel,
      secondLabel: '${i + 1}:v',
      outputLabel: nextVideoLabel,
      transition: transition,
      offsetSeconds: offsets.last,
      allowFallback: allowFallback,
    );
    chains.add(plan.filterComplex);
    warnings.addAll(plan.warnings);
    videoLabel = nextVideoLabel;

    if (includeAudio) {
      final nextAudioLabel = isLast ? audioOutputLabel : 'ax${i + 1}';
      if (transition.audioCrossfade) {
        chains.add(
          buildAcrossfadeFilter(
            firstLabel: audioLabel,
            secondLabel: '${i + 1}:a',
            outputLabel: nextAudioLabel,
            durationSeconds: transition.durationSeconds,
            curve: transition.audioCurve,
          ),
        );
      } else {
        // Audio butt-joint while video overlaps: the audio stream ends
        // up longer than video by the transition duration. That is the
        // user's explicit choice (audioCrossfade: false); warn, and use
        // concat for the joint.
        chains.add(
          '[$audioLabel][${i + 1}:a]concat=n=2:v=0:a=1[$nextAudioLabel]',
        );
        warnings.add(
          'transition $i: audio crossfade disabled; audio butt-joined '
          'with concat and will drift ${transition.durationSeconds}s '
          'later than video from here on',
        );
      }
      audioLabel = nextAudioLabel;
    }
    accumulated += nextClipDuration - transition.durationSeconds;
  }

  return FfmpegTransitionPlan(
    filterComplex: chains.join(';'),
    warnings: List<String>.unmodifiable(warnings),
    totalDurationSeconds: accumulated,
    offsetsSeconds: List<double>.unmodifiable(offsets),
  );
}
