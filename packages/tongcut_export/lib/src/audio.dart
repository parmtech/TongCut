/// Audio model (S10): volume keyframes, fades, ducking, EQ, loudness,
/// voice effects and noise reduction — as pure, testable maths plus the
/// FFmpeg filter strings that realise them.
///
/// Nothing here processes samples. Preview/export parity comes from both
/// paths evaluating the same model: preview calls the `evaluate`/`gainAt`
/// functions, export embeds [AudioChain.toFfmpegFilterChain].
library;

import 'dart:math' as math;

/// Linear gain <-> decibels. Silence is -infinity dB; [dbToLinear] of
/// very negative values underflows to 0, which is the desired behaviour.
double linearToDb(double linear) {
  if (linear < 0) {
    throw ArgumentError.value(linear, 'linear', 'gain must be >= 0');
  }
  if (linear == 0) return double.negativeInfinity;
  return 20 * (math.log(linear) / math.ln10);
}

double dbToLinear(double db) => math.pow(10, db / 20).toDouble();

String _fmt(double v) {
  // Compact, stable formatting for filter strings: 0.5000 -> "0.5".
  var s = v.toStringAsFixed(4);
  while (s.contains('.') && s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return s == '-0' ? '0' : s;
}

// ---------------------------------------------------------------------------
// Volume keyframes
// ---------------------------------------------------------------------------

enum KeyframeInterpolation {
  /// Straight line between keyframes.
  linear,

  /// Smoothstep (3t^2-2t^3) easing between keyframes.
  smooth,

  /// Hold the earlier value until the next keyframe (step).
  hold,
}

class VolumeKeyframe {
  VolumeKeyframe({required this.time, required this.gain}) {
    if (time.isNegative) {
      throw ArgumentError.value(time, 'time', 'must not be negative');
    }
    if (gain < 0 || gain > 4) {
      throw ArgumentError.value(
          gain, 'gain', 'linear gain must be in 0..4 (+12 dB max)');
    }
  }

  factory VolumeKeyframe.db({required Duration time, required double db}) =>
      VolumeKeyframe(time: time, gain: dbToLinear(db));

  final Duration time;

  /// Linear gain: 1.0 = unity, 0 = silence, 2.0 ≈ +6 dB.
  final double gain;

  double get gainDb => linearToDb(gain);
}

/// A sorted set of volume keyframes over a clip.
class VolumeEnvelope {
  VolumeEnvelope(List<VolumeKeyframe> keyframes,
      {this.interpolation = KeyframeInterpolation.linear})
      : keyframes = _sortedKeyframes(keyframes) {
    for (var i = 1; i < this.keyframes.length; i++) {
      if (this.keyframes[i].time == this.keyframes[i - 1].time) {
        throw ArgumentError(
            'duplicate keyframe time ${this.keyframes[i].time}');
      }
    }
  }

  final List<VolumeKeyframe> keyframes;
  final KeyframeInterpolation interpolation;

  static List<VolumeKeyframe> _sortedKeyframes(List<VolumeKeyframe> input) {
    final copy = List<VolumeKeyframe>.of(input);
    copy.sort((a, b) => a.time.compareTo(b.time));
    return List<VolumeKeyframe>.unmodifiable(copy);
  }

  bool get isEmpty => keyframes.isEmpty;

  /// Gain at [time]. Before the first keyframe the first gain holds;
  /// after the last, the last gain holds. An empty envelope is unity.
  double evaluate(Duration time) {
    if (keyframes.isEmpty) return 1;
    if (time <= keyframes.first.time) return keyframes.first.gain;
    if (time >= keyframes.last.time) return keyframes.last.gain;
    for (var i = 1; i < keyframes.length; i++) {
      final a = keyframes[i - 1];
      final b = keyframes[i];
      if (time <= b.time) {
        final span = (b.time - a.time).inMicroseconds;
        var t = (time - a.time).inMicroseconds / span;
        t = switch (interpolation) {
          KeyframeInterpolation.linear => t,
          KeyframeInterpolation.smooth => t * t * (3 - 2 * t),
          KeyframeInterpolation.hold => 0.0,
        };
        return a.gain + (b.gain - a.gain) * t;
      }
    }
    return keyframes.last.gain; // Unreachable given the guards above.
  }

  /// FFmpeg `volume` filter with a per-frame expression. Commas inside the
  /// expression are escaped (`\,`) because commas separate filters in a
  /// filtergraph. Hold interpolation is exact; linear is exact; smooth is
  /// approximated by the linear expression (documented divergence: the
  /// difference is at most the smoothstep/linear gap mid-segment).
  String toFfmpegFilter() {
    if (keyframes.isEmpty) return '';
    if (keyframes.length == 1) {
      return 'volume=${_fmt(keyframes.first.gain)}';
    }
    String seconds(Duration d) =>
        _fmt(d.inMicroseconds / Duration.microsecondsPerSecond);
    // Build from the last segment backwards: if(lt(t,T), seg, rest).
    var expr = _fmt(keyframes.last.gain);
    for (var i = keyframes.length - 1; i >= 1; i--) {
      final a = keyframes[i - 1];
      final b = keyframes[i];
      final seg = interpolation == KeyframeInterpolation.hold
          ? _fmt(a.gain)
          : '${_fmt(a.gain)}+(${_fmt(b.gain)}-${_fmt(a.gain)})'
              '*(t-${seconds(a.time)})/'
              '(${seconds(b.time)}-${seconds(a.time)})';
      expr = 'if(lt(t\\,${seconds(b.time)})\\,$seg\\,$expr)';
    }
    // Before the first keyframe, hold the first gain.
    expr = 'if(lt(t\\,${seconds(keyframes.first.time)})'
        '\\,${_fmt(keyframes.first.gain)}\\,${expr})';
    return "volume='$expr':eval=frame";
  }
}

// ---------------------------------------------------------------------------
// Fades
// ---------------------------------------------------------------------------

enum FadeCurve {
  linear('tri'),
  equalPower('qsin'),
  exponential('exp'),
  logarithmic('log');

  const FadeCurve(this.ffmpegName);

  /// `afade` curve name.
  final String ffmpegName;

  /// Gain for fade progress [t] in 0..1 (0 = silent end, 1 = full).
  double gainAt(double t) {
    final x = t.clamp(0.0, 1.0);
    return switch (this) {
      FadeCurve.linear => x,
      // Quarter-sine: pairs with a matching fade-out to constant power.
      FadeCurve.equalPower => math.sin(x * math.pi / 2),
      // Exponential approach: slow start. Normalised to hit 1 at x=1.
      FadeCurve.exponential => (math.exp(3 * x) - 1) / (math.exp(3) - 1),
      FadeCurve.logarithmic => math.log(1 + 9 * x) / math.log(10),
    };
  }
}

class FadeSpec {
  FadeSpec({
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
    this.curve = FadeCurve.equalPower,
  }) {
    if (fadeIn.isNegative || fadeOut.isNegative) {
      throw ArgumentError('fade durations must not be negative');
    }
  }

  final Duration fadeIn;
  final Duration fadeOut;
  final FadeCurve curve;

  bool get isNone => fadeIn == Duration.zero && fadeOut == Duration.zero;

  /// Combined fade gain at [time] within a clip of [clipDuration].
  /// Overlapping fade-in/out (short clip) multiply, which is the honest
  /// result of applying both fades; the clip simply never reaches unity.
  double gainAt(Duration time, Duration clipDuration) {
    if (clipDuration <= Duration.zero) {
      throw ArgumentError.value(
          clipDuration, 'clipDuration', 'must be positive');
    }
    var gain = 1.0;
    if (fadeIn > Duration.zero && time < fadeIn) {
      gain *= curve.gainAt(time.inMicroseconds / fadeIn.inMicroseconds);
    }
    final outStart = clipDuration - fadeOut;
    if (fadeOut > Duration.zero && time > outStart) {
      final remaining = clipDuration - time;
      gain *= curve.gainAt(remaining.inMicroseconds / fadeOut.inMicroseconds);
    }
    if (time.isNegative || time > clipDuration) return 0;
    return gain;
  }

  /// `afade` filters for a clip of [clipDuration] (empty if no fade).
  List<String> toFfmpegFilters(Duration clipDuration) {
    String seconds(Duration d) =>
        _fmt(d.inMicroseconds / Duration.microsecondsPerSecond);
    final filters = <String>[];
    if (fadeIn > Duration.zero) {
      filters.add('afade=t=in:st=0:d=${seconds(fadeIn)}'
          ':curve=${curve.ffmpegName}');
    }
    if (fadeOut > Duration.zero) {
      final start = clipDuration - fadeOut;
      if (start.isNegative) {
        throw ArgumentError(
            'fadeOut $fadeOut exceeds clipDuration $clipDuration');
      }
      filters.add('afade=t=out:st=${seconds(start)}:d=${seconds(fadeOut)}'
          ':curve=${curve.ffmpegName}');
    }
    return filters;
  }
}

// ---------------------------------------------------------------------------
// Ducking (music under voice)
// ---------------------------------------------------------------------------

class DuckingSpec {
  DuckingSpec({
    this.thresholdDb = -24,
    this.maxReductionDb = 12,
    this.ratio = 4,
    this.attack = const Duration(milliseconds: 50),
    this.release = const Duration(milliseconds: 300),
  }) {
    if (thresholdDb < -60 || thresholdDb > 0) {
      throw ArgumentError.value(
          thresholdDb, 'thresholdDb', 'must be in -60..0');
    }
    if (maxReductionDb < 0 || maxReductionDb > 36) {
      throw ArgumentError.value(
          maxReductionDb, 'maxReductionDb', 'must be in 0..36');
    }
    if (ratio < 1 || ratio > 20) {
      throw ArgumentError.value(ratio, 'ratio', 'must be in 1..20');
    }
    if (attack.isNegative || release.isNegative) {
      throw ArgumentError('attack/release must not be negative');
    }
  }

  /// Sidechain (voice) level above which ducking starts, dBFS.
  final double thresholdDb;

  /// Most the music is ever pulled down, in dB (positive number).
  final double maxReductionDb;

  /// For every [ratio] dB the voice rises above threshold, the music is
  /// pulled down by (ratio-1)/ratio of that excess — standard compressor
  /// maths, capped at [maxReductionDb].
  final double ratio;
  final Duration attack;
  final Duration release;

  /// Steady-state gain to apply to the music (<= 0 dB) for a sidechain
  /// level of [sidechainDb]. At/below threshold: 0 dB (no ducking).
  double gainDbForLevel(double sidechainDb) {
    if (sidechainDb <= thresholdDb) return 0;
    final excess = sidechainDb - thresholdDb;
    final reduction = math.min(maxReductionDb, excess * (ratio - 1) / ratio);
    return -reduction;
  }

  double gainLinearForLevel(double sidechainDb) =>
      dbToLinear(gainDbForLevel(sidechainDb));

  /// One smoothing step toward [targetDb] from [currentDb] over [dt]:
  /// attack time constant when ducking deeper, release when recovering.
  /// Exponential approach: `current + (target-current)*(1-exp(-dt/tau))`.
  double smoothGainDb({
    required double currentDb,
    required double targetDb,
    required Duration dt,
  }) {
    if (dt.isNegative) {
      throw ArgumentError.value(dt, 'dt', 'must not be negative');
    }
    final tau = targetDb < currentDb ? attack : release;
    if (tau == Duration.zero) return targetDb;
    final coeff = 1 - math.exp(-dt.inMicroseconds / tau.inMicroseconds);
    return currentDb + (targetDb - currentDb) * coeff;
  }

  /// FFmpeg `sidechaincompress` for the music stream with the voice as
  /// sidechain input. This is a two-input filter, so it is NOT part of
  /// [AudioChain]'s single-stream chain; the graph builder wires it as
  /// `[music][voice]sidechaincompress=...[out]`. Threshold is linear here.
  String toFfmpegSidechainFilter() {
    String ms(Duration d) => _fmt(d.inMicroseconds / 1000);
    return 'sidechaincompress=threshold=${_fmt(dbToLinear(thresholdDb))}'
        ':ratio=${_fmt(ratio)}:attack=${ms(attack)}:release=${ms(release)}';
  }
}

// ---------------------------------------------------------------------------
// EQ
// ---------------------------------------------------------------------------

enum EqBandType { peaking, lowShelf, highShelf }

class EqBand {
  EqBand({
    required this.frequencyHz,
    required this.gainDb,
    this.q = 1.0,
    this.type = EqBandType.peaking,
  }) {
    if (frequencyHz < 20 || frequencyHz > 20000) {
      throw ArgumentError.value(
          frequencyHz, 'frequencyHz', 'must be in 20..20000');
    }
    if (gainDb < -24 || gainDb > 24) {
      throw ArgumentError.value(gainDb, 'gainDb', 'must be in -24..24');
    }
    if (q < 0.1 || q > 10) {
      throw ArgumentError.value(q, 'q', 'must be in 0.1..10');
    }
  }

  final double frequencyHz;
  final double gainDb;
  final double q;
  final EqBandType type;

  bool get isFlat => gainDb == 0;

  /// FFmpeg filter for this band. Peaking uses `equalizer`; shelves use
  /// `lowshelf`/`highshelf`.
  String toFfmpegFilter() => switch (type) {
        EqBandType.peaking => 'equalizer=f=${_fmt(frequencyHz)}:width_type=q'
            ':width=${_fmt(q)}:g=${_fmt(gainDb)}',
        EqBandType.lowShelf => 'lowshelf=f=${_fmt(frequencyHz)}:width_type=q'
            ':width=${_fmt(q)}:g=${_fmt(gainDb)}',
        EqBandType.highShelf => 'highshelf=f=${_fmt(frequencyHz)}:width_type=q'
            ':width=${_fmt(q)}:g=${_fmt(gainDb)}',
      };
}

/// Named EQ starting points. Gains are modest on purpose; these are
/// presets, not mastering claims.
Map<String, List<EqBand>> eqPresets() => {
      'flat': [
        EqBand(frequencyHz: 100, gainDb: 0, type: EqBandType.lowShelf),
        EqBand(frequencyHz: 1000, gainDb: 0),
        EqBand(frequencyHz: 8000, gainDb: 0, type: EqBandType.highShelf),
      ],
      'voiceClarity': [
        EqBand(frequencyHz: 120, gainDb: -3, type: EqBandType.lowShelf),
        EqBand(frequencyHz: 3000, gainDb: 3, q: 0.8),
        EqBand(frequencyHz: 8000, gainDb: 2, type: EqBandType.highShelf),
      ],
      'bassBoost': [
        EqBand(frequencyHz: 80, gainDb: 6, type: EqBandType.lowShelf),
        EqBand(frequencyHz: 250, gainDb: 2),
      ],
      'trebleBoost': [
        EqBand(frequencyHz: 6000, gainDb: 3),
        EqBand(frequencyHz: 12000, gainDb: 4, type: EqBandType.highShelf),
      ],
    };

// ---------------------------------------------------------------------------
// Loudness normalisation
// ---------------------------------------------------------------------------

class LoudnessTarget {
  LoudnessTarget({
    required this.integratedLufs,
    this.truePeakDbTp = -1,
    this.loudnessRange = 11,
  }) {
    if (integratedLufs < -70 || integratedLufs > -5) {
      throw ArgumentError.value(
          integratedLufs, 'integratedLufs', 'must be in -70..-5');
    }
    if (truePeakDbTp > 0 || truePeakDbTp < -9) {
      throw ArgumentError.value(
          truePeakDbTp, 'truePeakDbTp', 'must be in -9..0');
    }
    if (loudnessRange < 1 || loudnessRange > 50) {
      throw ArgumentError.value(
          loudnessRange, 'loudnessRange', 'must be in 1..50');
    }
  }

  final double integratedLufs;
  final double truePeakDbTp;
  final double loudnessRange;

  /// Common delivery targets. Platforms change these; treat as defaults
  /// the user can override, not guarantees of platform behaviour.
  static final LoudnessTarget streaming = LoudnessTarget(integratedLufs: -14);
  static final LoudnessTarget podcast = LoudnessTarget(integratedLufs: -16);
  static final LoudnessTarget broadcast =
      LoudnessTarget(integratedLufs: -23, truePeakDbTp: -1);

  /// Gain (dB) to reach the target from a measured integrated loudness,
  /// capped so the measured true peak does not exceed the ceiling. If the
  /// peak cap binds, the result lands below target — that is reported by
  /// [peakCappedGainDb] returning less than the naive gain, never hidden.
  double gainDbFor({
    required double measuredLufs,
    required double measuredTruePeakDbTp,
  }) {
    final naive = integratedLufs - measuredLufs;
    final peakCap = truePeakDbTp - measuredTruePeakDbTp;
    return math.min(naive, peakCap);
  }

  bool isPeakCapped({
    required double measuredLufs,
    required double measuredTruePeakDbTp,
  }) =>
      (integratedLufs - measuredLufs) > (truePeakDbTp - measuredTruePeakDbTp);

  /// FFmpeg `loudnorm` (single-pass; a measured two-pass run is a
  /// platform-layer refinement and would pass measured_* values).
  String toFfmpegFilter() =>
      'loudnorm=I=${_fmt(integratedLufs)}:TP=${_fmt(truePeakDbTp)}'
      ':LRA=${_fmt(loudnessRange)}';
}

// ---------------------------------------------------------------------------
// Voice effects + noise reduction
// ---------------------------------------------------------------------------

class VoiceEffectParams {
  VoiceEffectParams({
    this.pitchSemitones = 0,
    this.echoDelay = Duration.zero,
    this.echoDecay = 0.4,
    this.sampleRate = 48000,
  }) {
    if (pitchSemitones < -12 || pitchSemitones > 12) {
      throw ArgumentError.value(
          pitchSemitones, 'pitchSemitones', 'must be in -12..12');
    }
    if (echoDelay.isNegative || echoDelay > const Duration(seconds: 2)) {
      throw ArgumentError.value(echoDelay, 'echoDelay', 'must be in 0..2s');
    }
    if (echoDecay < 0 || echoDecay > 1) {
      throw ArgumentError.value(echoDecay, 'echoDecay', 'must be in 0..1');
    }
    if (sampleRate != 44100 && sampleRate != 48000) {
      throw ArgumentError.value(
          sampleRate, 'sampleRate', 'must be 44100 or 48000');
    }
  }

  /// Pitch shift in semitones (+12 = one octave up), tempo preserved.
  final double pitchSemitones;

  /// Echo delay; zero disables echo.
  final Duration echoDelay;

  /// Echo decay 0..1 (how much of each repeat survives).
  final double echoDecay;
  final int sampleRate;

  bool get isNone => pitchSemitones == 0 && echoDelay == Duration.zero;

  /// Frequency ratio for the pitch shift: 2^(semitones/12).
  double get pitchRatio => math.pow(2, pitchSemitones / 12).toDouble();

  static VoiceEffectParams chipmunk() => VoiceEffectParams(pitchSemitones: 7);
  static VoiceEffectParams deepVoice() => VoiceEffectParams(pitchSemitones: -5);
  static VoiceEffectParams hallEcho() => VoiceEffectParams(
      echoDelay: const Duration(milliseconds: 180), echoDecay: 0.45);

  /// FFmpeg filters. Pitch: `asetrate` shifts pitch+tempo, `aresample`
  /// restores the sample rate, `atempo` restores duration (chained if
  /// the compensation falls outside one atempo's 0.5..2.0 safe range).
  List<String> toFfmpegFilters() {
    final filters = <String>[];
    if (pitchSemitones != 0) {
      final ratio = pitchRatio;
      filters.add('asetrate=${(sampleRate * ratio).round()}');
      filters.add('aresample=$sampleRate');
      var tempo = 1 / ratio;
      while (tempo < 0.5) {
        filters.add('atempo=0.5');
        tempo /= 0.5;
      }
      while (tempo > 2.0) {
        filters.add('atempo=2.0');
        tempo /= 2.0;
      }
      filters.add('atempo=${_fmt(tempo)}');
    }
    if (echoDelay > Duration.zero) {
      final delayMs = echoDelay.inMilliseconds;
      filters.add('aecho=0.8:0.9:$delayMs:${_fmt(echoDecay)}');
    }
    return filters;
  }
}

enum NoiseType { white, vinyl, shellac }

class NoiseReductionParams {
  NoiseReductionParams({
    this.strength = 0.5,
    this.noiseFloorDb = -50,
    this.noiseType = NoiseType.white,
    this.highPassHz,
  }) {
    if (strength < 0 || strength > 1) {
      throw ArgumentError.value(strength, 'strength', 'must be in 0..1');
    }
    if (noiseFloorDb < -80 || noiseFloorDb > -20) {
      throw ArgumentError.value(
          noiseFloorDb, 'noiseFloorDb', 'must be in -80..-20');
    }
    if (highPassHz != null && (highPassHz! < 20 || highPassHz! > 1000)) {
      throw ArgumentError.value(
          highPassHz, 'highPassHz', 'must be in 20..1000');
    }
  }

  /// 0 = off, 1 = maximum. Mapped to afftdn `nr` 0..24 dB: beyond ~24 dB
  /// FFT denoising artefacts (musical noise) usually outweigh the benefit,
  /// so the model caps there instead of exposing the filter's full range.
  final double strength;
  final double noiseFloorDb;
  final NoiseType noiseType;

  /// Optional rumble-cut high-pass before denoising.
  final double? highPassHz;

  bool get isOff => strength == 0 && highPassHz == null;

  double get reductionDb => strength * 24;

  List<String> toFfmpegFilters() {
    final filters = <String>[];
    if (highPassHz != null) {
      filters.add('highpass=f=${_fmt(highPassHz!)}');
    }
    if (strength > 0) {
      filters.add('afftdn=nr=${_fmt(reductionDb)}'
          ':nf=${_fmt(noiseFloorDb)}:nt=${noiseType.name}');
    }
    return filters;
  }
}

// ---------------------------------------------------------------------------
// Combined single-stream chain
// ---------------------------------------------------------------------------

/// Everything that can apply to one audio stream, in signal order:
/// noise reduction -> EQ -> voice effect -> volume envelope -> fades ->
/// loudness. Ducking is excluded (two-input; see [DuckingSpec]).
class AudioChain {
  AudioChain({
    this.noiseReduction,
    this.eqBands = const [],
    this.voiceEffect,
    VolumeEnvelope? volume,
    this.fade,
    this.loudness,
  }) : volume = volume ?? VolumeEnvelope(const []);

  final NoiseReductionParams? noiseReduction;
  final List<EqBand> eqBands;
  final VoiceEffectParams? voiceEffect;
  final VolumeEnvelope volume;
  final FadeSpec? fade;
  final LoudnessTarget? loudness;

  bool get isEmpty =>
      (noiseReduction?.isOff ?? true) &&
      eqBands.every((b) => b.isFlat) &&
      (voiceEffect?.isNone ?? true) &&
      volume.isEmpty &&
      (fade?.isNone ?? true) &&
      loudness == null;

  /// FFmpeg `-af` value for a clip of [clipDuration], or '' when the chain
  /// does nothing (caller then omits `-af` entirely). Flat EQ bands are
  /// dropped rather than emitted as no-op filters.
  String toFfmpegFilterChain(Duration clipDuration) {
    final filters = <String>[
      ...?noiseReduction?.toFfmpegFilters(),
      for (final band in eqBands)
        if (!band.isFlat) band.toFfmpegFilter(),
      ...?voiceEffect?.toFfmpegFilters(),
      if (!volume.isEmpty) volume.toFfmpegFilter(),
      ...?fade?.toFfmpegFilters(clipDuration),
      if (loudness != null) loudness!.toFfmpegFilter(),
    ];
    return filters.join(',');
  }

  /// Preview gain at [time]: envelope x fades. (EQ/voice/loudness change
  /// timbre/level in ways a scalar gain cannot represent; preview audio
  /// processing applies those in the engine, this is the gain stage.)
  double gainAt(Duration time, Duration clipDuration) =>
      volume.evaluate(time) * (fade?.gainAt(time, clipDuration) ?? 1);
}
