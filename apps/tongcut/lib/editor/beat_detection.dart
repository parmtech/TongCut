import 'dart:math' as math;
import 'dart:typed_data';

/// Classic-DSP beat detection (audio slice 3, tally 6.8). No AI,
/// no model: spectral-flux onset envelope → autocorrelation tempo
/// estimate → beat-grid phase search → per-beat onset refinement.
/// All maths here is pure Dart over mono PCM decoded by the
/// bundled FFmpeg (see [beatDecodeArgs]); the controller maps the
/// detected source times onto the timeline as beat markers.
///
/// Honest limits, stated in the Audio sheet: this hears a steady
/// pulse (drums, clicks, most pop/dance music). Rubato, sparse or
/// heavily swung material can land on half/double tempo or fail —
/// low-confidence results are refused instead of placing wrong
/// markers, and manual beat markers always remain available.

/// Decode rate for beat analysis: enough for onset timing
/// (~23 ms hop) and cheap on long clips.
const int beatSampleRate = 22050;

/// FFT frame / hop for the onset envelope.
const int _frameSize = 1024;
const int _hopSize = 256;

/// Tempo search range (BPM).
const double beatMinBpm = 40;
const double beatMaxBpm = 200;

/// Minimum confidence (0..1) before detected beats are placed.
const double beatConfidenceFloor = 0.18;

/// One detection result: tempo, beat times from the start of the
/// analysed window, and a 0..1 confidence.
class BeatDetection {
  const BeatDetection({
    required this.bpm,
    required this.beats,
    required this.confidence,
  });

  final double bpm;

  /// Beat positions from the analysed window's start, ascending.
  final List<Duration> beats;

  /// 0..1; below [beatConfidenceFloor] callers must refuse.
  final double confidence;
}

/// FFmpeg args decoding [source]'s first audio stream window
/// [start]..[start]+[duration] to raw mono PCM for [detectBeats].
List<String> beatDecodeArgs(
  String source,
  String outputPcm, {
  Duration start = Duration.zero,
  Duration? duration,
}) => [
  '-y',
  '-v',
  'error',
  if (start > Duration.zero) ...['-ss', _sec(start)],
  '-i',
  source,
  '-map',
  '0:a:0',
  '-vn',
  if (duration != null) ...['-t', _sec(duration)],
  '-ac',
  '1',
  '-ar',
  '$beatSampleRate',
  '-c:a',
  'pcm_s16le',
  '-f',
  's16le',
  outputPcm,
];

String _sec(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(6);

/// Detects beats in mono s16le [pcm] at [sampleRate].
///
/// Returns null when there is not enough audio, the audio is
/// (near-)silent, or no periodic pulse stands out — callers
/// report that honestly instead of inventing a grid.
BeatDetection? detectBeats(Uint8List pcm, {int sampleRate = beatSampleRate}) {
  final sampleCount = pcm.length ~/ 2;
  final seconds = sampleCount / sampleRate;
  // Need at least ~4 beats at the slowest tempo to judge period.
  if (seconds < 6) return null;
  final data = ByteData.sublistView(pcm);
  final samples = Float64List(sampleCount);
  var peak = 0.0;
  for (var i = 0; i < sampleCount; i++) {
    final v = data.getInt16(i * 2, Endian.little) / 32768.0;
    samples[i] = v;
    peak = math.max(peak, v.abs());
  }
  if (peak < 0.01) return null; // silence / near-silence

  final onset = _onsetEnvelope(samples);
  if (onset.length < 64) return null;
  final hopSeconds = _hopSize / sampleRate;

  // Autocorrelation over lags for beatMinBpm..beatMaxBpm, with a
  // mild log-tempo prior centred on 120 BPM so exact octave ties
  // break toward the musically common range (never overrides a
  // clearly stronger period).
  final minLag = math.max(2, (60 / beatMaxBpm / hopSeconds).floor());
  final maxLag = math.min(
    onset.length ~/ 2,
    (60 / beatMinBpm / hopSeconds).ceil(),
  );
  if (maxLag <= minLag) return null;
  var energy = 0.0;
  for (final v in onset) {
    energy += v * v;
  }
  if (energy <= 0) return null;

  double autocorr(int lag) {
    var sum = 0.0;
    for (var i = 0; i + lag < onset.length; i++) {
      sum += onset[i] * onset[i + lag];
    }
    return sum / (onset.length - lag);
  }

  var bestLag = -1;
  var bestScore = -1.0;
  var bestRaw = 0.0;
  for (var lag = minLag; lag <= maxLag; lag++) {
    final raw = autocorr(lag);
    final bpm = 60 / (lag * hopSeconds);
    final prior = math.exp(
      -0.5 * math.pow(math.log(bpm / 120) / math.log(2) / 1.2, 2),
    );
    final score = raw * (0.65 + 0.35 * prior);
    if (score > bestScore) {
      bestScore = score;
      bestRaw = raw;
      bestLag = lag;
    }
  }
  if (bestLag < 0) return null;
  // Octave correction: autocorrelation at twice the true period
  // is nearly as strong, so prefer the half lag when it carries
  // most of the strength (a real half-time pulse has weak
  // onsets between beats and fails this test).
  while (bestLag ~/ 2 >= minLag) {
    final half = (bestLag / 2).round();
    final halfRaw = autocorr(half);
    if (halfRaw < 0.72 * bestRaw) break;
    bestLag = half;
    bestRaw = halfRaw;
  }
  // Normalised periodicity strength 0..~1.
  final meanSquare = energy / onset.length;
  final periodicity = (bestRaw / meanSquare).clamp(0.0, 1.0).toDouble();
  if (periodicity < 0.08) return null;

  // Refine the period by parabolic interpolation of the
  // autocorrelation peak (sub-hop tempo accuracy).
  var periodFrames = bestLag.toDouble();
  if (bestLag > minLag && bestLag < maxLag) {
    final a = autocorr(bestLag - 1);
    final b = bestRaw;
    final c = autocorr(bestLag + 1);
    final denom = a - 2 * b + c;
    if (denom != 0) {
      periodFrames += (0.5 * (a - c) / denom).clamp(-0.5, 0.5).toDouble();
    }
  }
  final bpm = 60 / (periodFrames * hopSeconds);

  // Phase search: offset in [0, period) maximising onset mass on
  // the grid (linear interpolation between envelope frames).
  double onsetAt(double frame) {
    if (frame < 0 || frame >= onset.length - 1) return 0;
    final i = frame.floor();
    final frac = frame - i;
    return onset[i] * (1 - frac) + onset[i + 1] * frac;
  }

  var bestOffset = 0.0;
  var bestGrid = -1.0;
  const phaseSteps = 64;
  for (var s = 0; s < phaseSteps; s++) {
    final offset = periodFrames * s / phaseSteps;
    var sum = 0.0;
    var count = 0;
    for (var f = offset; f < onset.length; f += periodFrames) {
      sum += onsetAt(f);
      count++;
    }
    final mean = count == 0 ? 0.0 : sum / count;
    if (mean > bestGrid) {
      bestGrid = mean;
      bestOffset = offset;
    }
  }

  // Beat times, each refined to the strongest onset within
  // ±18% of a period (keeps the grid honest on human timing
  // without letting a beat jump to its neighbour).
  final beats = <Duration>[];
  final refine = periodFrames * 0.18;
  for (var f = bestOffset; f < onset.length; f += periodFrames) {
    var bestFrame = f;
    var bestValue = onsetAt(f);
    final from = math.max(0, (f - refine).floor());
    final to = math.min(onset.length - 1, (f + refine).ceil());
    for (var i = from; i <= to; i++) {
      if (onset[i] > bestValue) {
        bestValue = onset[i];
        bestFrame = i.toDouble();
      }
    }
    // Envelope frame f covers samples [f*hop, f*hop+frame); the
    // onset energy centres near the frame middle.
    final at = Duration(
      microseconds: ((bestFrame * _hopSize + _frameSize / 2) / sampleRate * 1e6)
          .round(),
    );
    if (beats.isEmpty || at > beats.last) beats.add(at);
  }
  if (beats.length < 4) return null;

  // Confidence blends periodicity with how much onset mass sits
  // on the grid versus the envelope average.
  var onsetMean = 0.0;
  for (final v in onset) {
    onsetMean += v;
  }
  onsetMean /= onset.length;
  final gridRatio = onsetMean <= 0
      ? 0.0
      : (bestGrid / (onsetMean * 2.5)).clamp(0.0, 1.0).toDouble();
  final confidence = (0.6 * periodicity + 0.4 * gridRatio)
      .clamp(0.0, 1.0)
      .toDouble();
  return BeatDetection(bpm: bpm, beats: beats, confidence: confidence);
}

/// Spectral-flux onset envelope: Hann-windowed FFT magnitude,
/// positive frame-to-frame increases summed, half-wave rectified
/// and mean-removed. Classic onset detection, no learned model.
Float64List _onsetEnvelope(Float64List samples) {
  final frameCount = samples.length <= _frameSize
      ? 0
      : (samples.length - _frameSize) ~/ _hopSize + 1;
  if (frameCount <= 0) return Float64List(0);
  final window = Float64List(_frameSize);
  for (var i = 0; i < _frameSize; i++) {
    window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (_frameSize - 1));
  }
  final flux = Float64List(frameCount);
  var magnitudeTotal = 0.0;
  Float64List? previous;
  final re = Float64List(_frameSize);
  final im = Float64List(_frameSize);
  for (var frame = 0; frame < frameCount; frame++) {
    final start = frame * _hopSize;
    for (var i = 0; i < _frameSize; i++) {
      re[i] = samples[start + i] * window[i];
      im[i] = 0;
    }
    _fft(re, im);
    final magnitude = Float64List(_frameSize ~/ 2);
    for (var bin = 0; bin < magnitude.length; bin++) {
      magnitude[bin] = math.sqrt(re[bin] * re[bin] + im[bin] * im[bin]);
    }
    for (final m in magnitude) {
      magnitudeTotal += m;
    }
    if (previous != null) {
      var sum = 0.0;
      for (var bin = 0; bin < magnitude.length; bin++) {
        final diff = magnitude[bin] - previous[bin];
        if (diff > 0) sum += diff;
      }
      flux[frame] = sum;
    }
    previous = magnitude;
  }
  // Normalise, then subtract a ~1 s local mean (adaptive
  // threshold): steady tones/pads produce near-constant flux and
  // cancel out, while percussive onsets stand above their
  // neighbourhood. Autocorrelation then measures periodicity,
  // not overall loudness.
  var maxFlux = 0.0;
  for (final v in flux) {
    maxFlux = math.max(maxFlux, v);
  }
  if (maxFlux <= 0) return Float64List(0);
  // Absolute onset strength: peak flux as a fraction of the mean
  // spectral magnitude. Steady pads/tones only wobble by a few
  // percent (frame-phase artefacts); real percussive onsets jump
  // by a large fraction. Below the floor there is no pulse to
  // find, however periodic the wobble looks.
  final meanMagnitude = magnitudeTotal / frameCount;
  if (meanMagnitude <= 0 || maxFlux / meanMagnitude < 0.18) {
    return Float64List(0);
  }
  for (var i = 0; i < flux.length; i++) {
    flux[i] /= maxFlux;
  }
  const localWindow = 86; // ~1 s at hop 256 / 22050 Hz
  final prefix = Float64List(flux.length + 1);
  for (var i = 0; i < flux.length; i++) {
    prefix[i + 1] = prefix[i] + flux[i];
  }
  final out = Float64List(flux.length);
  for (var i = 0; i < flux.length; i++) {
    final from = math.max(0, i - localWindow);
    final to = math.min(flux.length, i + localWindow + 1);
    final localMean = (prefix[to] - prefix[from]) / (to - from);
    out[i] = math.max(0.0, flux[i] - 1.6 * localMean);
  }
  return out;
}

/// In-place iterative radix-2 FFT (length must be a power of 2).
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var length = 2; length <= n; length <<= 1) {
    final angle = -2 * math.pi / length;
    final wRe = math.cos(angle);
    final wIm = math.sin(angle);
    for (var i = 0; i < n; i += length) {
      var curRe = 1.0;
      var curIm = 0.0;
      for (var j = 0; j < length ~/ 2; j++) {
        final uRe = re[i + j];
        final uIm = im[i + j];
        final vRe =
            re[i + j + length ~/ 2] * curRe - im[i + j + length ~/ 2] * curIm;
        final vIm =
            re[i + j + length ~/ 2] * curIm + im[i + j + length ~/ 2] * curRe;
        re[i + j] = uRe + vRe;
        im[i + j] = uIm + vIm;
        re[i + j + length ~/ 2] = uRe - vRe;
        im[i + j + length ~/ 2] = uIm - vIm;
        final nextRe = curRe * wRe - curIm * wIm;
        curIm = curRe * wIm + curIm * wRe;
        curRe = nextRe;
      }
    }
  }
}
