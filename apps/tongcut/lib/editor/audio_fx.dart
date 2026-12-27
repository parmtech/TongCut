import 'dart:math' as math;

import 'package:tongcut_core/tongcut_core.dart' as core;

import 'audio_depth2.dart' show clipLoudnessFilter;

/// N4e audio depth: one compiler for per-clip audio processing,
/// shared by the preview-audio mix (preview_audio.dart) and the
/// export planner (export_planner.dart) so preview = export for
/// every filter below, byte-for-byte in the filtergraph.
///
/// Clip property conventions (JSON-safe, round-trip `.tongcut`):
/// - `fadeInMs` / `fadeOutMs` (existing L1) + `fadeCurve`
///   (`tri` linear, default; `qsin` smooth quarter-sine).
/// - `eqLowDb` / `eqMidDb` / `eqHighDb`: 3-band peaking EQ gains
///   in dB, -12..+12 (100 Hz / 1 kHz / 8 kHz, FFmpeg `equalizer`).
/// - `noiseReduction`: 0..1 strength, compiled to `afftdn`
///   (nr 6..30, noise floor -50..-20 dB as strength rises).
/// - `voiceFx`: own preset id (see [voiceFxPresets]) — pitch
///   (asetrate+atempo, duration preserved), echo/hall (aecho),
///   robot (tremolo+presence EQ), telephone (band-limit).
/// - `duckAmountDb`: 0..24 — this clip is sidechain-compressed
///   under the mix of every non-ducking audible source (the
///   voiceover / talking-video bus) via `sidechaincompress`.
/// - `loudnessTargetLufs` / `loudnessGainDb`: measured loudness
///   normalisation (audio_depth2.dart) — exact linear gain from a
///   loudnorm analysis pass, applied last in this chain.
/// - `audioRole`: `voice` (never ducked; a ducking trigger) or
///   `music` (label only). `voiceover: true` marks a clip the
///   voiceover recorder placed.
///
/// All filters are native FFmpeg (LGPL-clean in the pinned build):
/// equalizer/afftdn/aecho/tremolo/highpass/lowpass/asetrate/
/// atempo/sidechaincompress/amix/asplit/afade. No AI anywhere:
/// noise reduction is classic FFT spectral gating, voice effects
/// are classic DSP presets.
class VoiceFxPreset {
  const VoiceFxPreset(this.id, this.label, this.filters);
  final String id;
  final String label;

  /// FFmpeg filters, applied at 48 kHz stereo (both planners
  /// resample before this chain, so pitch maths is exact).
  final List<String> filters;
}

/// TongCut's own voice-effect presets (no external assets).
const voiceFxPresets = <VoiceFxPreset>[
  VoiceFxPreset('deep', 'Deep', [
    'asetrate=36000',
    'aresample=48000',
    'atempo=1.333333',
  ]),
  VoiceFxPreset('chipmunk', 'Chipmunk', [
    'asetrate=72000',
    'aresample=48000',
    'atempo=0.666667',
  ]),
  VoiceFxPreset('echo', 'Echo', ['aecho=0.8:0.85:220:0.35']),
  VoiceFxPreset('hall', 'Hall', ['aecho=0.8:0.7:70|140:0.35|0.2']),
  VoiceFxPreset('robot', 'Robot', [
    'tremolo=f=28:d=0.75',
    'equalizer=f=1200:width_type=o:width=1:g=6',
  ]),
  VoiceFxPreset('telephone', 'Telephone', ['highpass=f=300', 'lowpass=f=3400']),
];

VoiceFxPreset? voiceFxPresetById(String? id) {
  for (final preset in voiceFxPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

double _propNum(core.Clip clip, String key, double fallback) {
  final value = clip.properties[key];
  return value is num ? value.toDouble() : fallback;
}

String _num(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  return v
      .toStringAsFixed(6)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// Fade curve id stored on [clip] (`tri` unless `qsin`).
String fadeCurveOf(core.Clip clip) =>
    clip.properties['fadeCurve'] == 'qsin' ? 'qsin' : 'tri';

/// Gain multiplier of a fade at progress [x] (0..1 into the fade).
/// `tri` is FFmpeg afade's linear curve; `qsin` is its
/// quarter-sine curve, sin(x * pi/2). Preview gain maths and the
/// preview volume expression use this same shape export's
/// `afade=...:curve=` applies.
double fadeCurveGain(String curve, double x) {
  final clamped = x.clamp(0.0, 1.0).toDouble();
  return curve == 'qsin' ? math.sin(clamped * math.pi / 2) : clamped;
}

/// Export `afade` filters for [clip] (empty when no fades set).
List<String> fadeFilters(core.Clip clip) {
  final fadeInMs = _propNum(clip, 'fadeInMs', 0);
  final fadeOutMs = _propNum(clip, 'fadeOutMs', 0);
  final curve = fadeCurveOf(clip);
  final curveArg = curve == 'tri' ? '' : ':curve=$curve';
  return [
    if (fadeInMs > 0) 'afade=t=in:st=0:d=${_num(fadeInMs / 1000)}$curveArg',
    if (fadeOutMs > 0)
      'afade=t=out:st=${_num(math.max(0, clip.duration.inMicroseconds / 1e6 - fadeOutMs / 1000))}'
          ':d=${_num(fadeOutMs / 1000)}$curveArg',
  ];
}

/// EQ band gains (dB) stored on [clip], clamped to -12..+12.
({double low, double mid, double high}) eqGainsOf(core.Clip clip) => (
  low: _propNum(clip, 'eqLowDb', 0).clamp(-12.0, 12.0).toDouble(),
  mid: _propNum(clip, 'eqMidDb', 0).clamp(-12.0, 12.0).toDouble(),
  high: _propNum(clip, 'eqHighDb', 0).clamp(-12.0, 12.0).toDouble(),
);

/// Noise-reduction strength 0..1 stored on [clip].
double noiseReductionOf(core.Clip clip) =>
    _propNum(clip, 'noiseReduction', 0).clamp(0.0, 1.0).toDouble();

/// Ducking amount (dB) stored on [clip], clamped 0..24. A clip
/// whose role is `voice` never ducks — it is a trigger.
double duckAmountDbOf(core.Clip clip) {
  if (clip.properties['audioRole'] == 'voice') return 0;
  return _propNum(clip, 'duckAmountDb', 0).clamp(0.0, 24.0).toDouble();
}

/// True when [clip] carries any N4e processing (EQ / noise /
/// voice effect), for status lines and the sheet summary.
bool hasAudioFx(core.Clip clip) => audioFxFilters(clip).isNotEmpty;

/// The per-clip processing chain both planners insert after
/// volume/fades and the 48 kHz stereo resample, before delay/pad:
/// noise reduction, then EQ, then the voice effect. Throws
/// [FormatException] on an unknown `voiceFx` id so a hand-edited
/// project fails closed instead of silently dropping the effect.
List<String> audioFxFilters(core.Clip clip) {
  final filters = <String>[];
  final noise = noiseReductionOf(clip);
  if (noise > 0) {
    // Strength maps to afftdn's two knobs together: reduction
    // amount and the noise floor it gates below. Measured on
    // synthetic noise+tone (see audio_depth_test): full strength
    // drops the noise band ~19 dB while the tone band holds.
    filters.add(
      'afftdn=nr=${_num(6 + 24 * noise)}:nf=${_num(-50 + 30 * noise)}',
    );
  }
  final eq = eqGainsOf(clip);
  if (eq.low != 0) {
    filters.add('equalizer=f=100:width_type=o:width=2:g=${_num(eq.low)}');
  }
  if (eq.mid != 0) {
    filters.add('equalizer=f=1000:width_type=o:width=1.5:g=${_num(eq.mid)}');
  }
  if (eq.high != 0) {
    filters.add('equalizer=f=8000:width_type=o:width=2:g=${_num(eq.high)}');
  }
  final fxId = clip.properties['voiceFx'];
  if (fxId != null && fxId != '') {
    final preset = voiceFxPresetById(fxId is String ? fxId : null);
    if (preset == null) {
      throw FormatException('unknown voiceFx preset "$fxId"');
    }
    filters.addAll(preset.filters);
  }
  // Measured loudness gain last, so it corrects the processed
  // clip level; identical in preview mix and export.
  final loudness = clipLoudnessFilter(clip);
  if (loudness != null) filters.add(loudness);
  return filters;
}

/// One audible source entering the final mix.
class AudioMixSource {
  const AudioMixSource(this.label, {this.duckAmountDb = 0});

  /// Filtergraph label (without brackets) of this source.
  final String label;

  /// 0 = trigger/plain source; >0 = sidechain-ducked under the
  /// trigger bus by roughly this many dB at full voice level.
  final double duckAmountDb;
}

/// Builds the final-mix chains shared by preview and export.
///
/// Without ducking this is the plain `amix=normalize=0` both
/// planners already used. With ducking, every non-ducking source
/// is mixed into a trigger bus (the voice), split to feed each
/// ducking source's `sidechaincompress` plus the final mix, and
/// the ducked sources join the final mix at their original
/// positions (so export's `duration=first` still sees the base
/// bus first). [outputSuffix] is appended to the last filter —
/// `[afinal]` / `[pafinal]`, or `,anullsink` for GIF export.
/// [amixOptions] carries export's
/// `:duration=first:dropout_transition=0` (preview caps with -t).
List<String> buildAudioMixChains({
  required List<AudioMixSource> sources,
  required String outputSuffix,
  required String prefix,
  String amixOptions = '',
}) {
  assert(sources.isNotEmpty);
  final ducking = sources.where((s) => s.duckAmountDb > 0).toList();
  final triggers = sources.where((s) => s.duckAmountDb <= 0).toList();
  if (sources.length == 1) {
    return ['[${sources.single.label}]anull$outputSuffix'];
  }
  if (ducking.isEmpty || triggers.isEmpty) {
    final inputs = sources.map((s) => '[${s.label}]').join();
    return [
      '${inputs}amix=inputs=${sources.length}$amixOptions'
          ':normalize=0$outputSuffix',
    ];
  }
  final chains = <String>[];
  // sidechaincompress needs matching rate/layout/format on both
  // inputs; normalise every source to 48 kHz stereo float first.
  String normalised(AudioMixSource source, int index) {
    final label = '${prefix}src$index';
    chains.add(
      '[${source.label}]aresample=48000'
      ',aformat=sample_fmts=fltp:channel_layouts=stereo[$label]',
    );
    return label;
  }

  final normalisedLabels = {
    for (var i = 0; i < sources.length; i++)
      sources[i].label: normalised(sources[i], i),
  };
  // Trigger bus: the voice mix that drives every compressor.
  final String triggerBus;
  if (triggers.length == 1) {
    triggerBus = normalisedLabels[triggers.single.label]!;
  } else {
    triggerBus = '${prefix}trig';
    final inputs = triggers.map((s) => '[${normalisedLabels[s.label]}]').join();
    chains.add(
      '${inputs}amix=inputs=${triggers.length}:normalize=0[$triggerBus]',
    );
  }
  // One copy for the final mix, one per ducking source.
  final copies = ducking.length + 1;
  final copyLabels = [for (var i = 0; i < copies; i++) '${prefix}sc$i'];
  chains.add(
    '[$triggerBus]asplit=$copies${copyLabels.map((l) => '[$l]').join()}',
  );
  final duckedLabels = <String, String>{};
  for (var i = 0; i < ducking.length; i++) {
    final source = ducking[i];
    final out = '${prefix}duck$i';
    // Amount (dB the user asked for) -> compressor ratio: 6 dB
    // ducks gently (ratio ~5.5), 12 dB firmly (~10, measured
    // ~8 dB under a full-level voice), 24 dB hard (ratio cap 20).
    final ratio = (1 + source.duckAmountDb * 0.75).clamp(2.0, 20.0);
    chains.add(
      '[${normalisedLabels[source.label]}][${copyLabels[i + 1]}]'
      'sidechaincompress=threshold=0.02:ratio=${_num(ratio.toDouble())}'
      ':attack=20:release=350:makeup=1:knee=2:detection=rms[$out]',
    );
    duckedLabels[source.label] = out;
  }
  final finalInputs = <String>[];
  var triggerPlaced = false;
  for (final source in sources) {
    if (source.duckAmountDb > 0) {
      finalInputs.add('[${duckedLabels[source.label]}]');
    } else if (!triggerPlaced) {
      finalInputs.add('[${copyLabels.first}]');
      triggerPlaced = true;
    }
  }
  chains.add(
    '${finalInputs.join()}amix=inputs=${finalInputs.length}$amixOptions'
    ':normalize=0$outputSuffix',
  );
  return chains;
}
