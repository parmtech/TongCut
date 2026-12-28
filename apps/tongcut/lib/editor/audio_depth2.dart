import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart' show chunkedReverseChains;

import 'motion_edit.dart' show StoredSpeedCurve, variableSpeedAudioChains;

/// Audio depth 2: timeline waveforms, loudness normalisation and
/// audio extraction (the slice after N4e's EQ/noise/voice/ducking).
///
/// - **Waveform**: each media file's audio is decoded once by the
///   bundled FFmpeg to mono 8 kHz s16le PCM and reduced here to
///   min/max peaks (50 buckets/second). Peaks are cached on disk
///   keyed by a sampled-content SHA-256 of the source (same
///   trade-off as generated proxies: size + head/middle/tail chunks,
///   so a changed file lands on a different key instead of serving
///   stale peaks). The timeline paints the clip's source window
///   (trim/speed/reverse honoured); while peaks generate, clips say
///   so honestly instead of painting a fake flat line.
/// - **Loudness**: a real `loudnorm` analysis pass measures
///   integrated loudness + true peak; the applied correction is the
///   exact measured linear gain to the target, capped so the true
///   peak stays under the ceiling. One `volume=<gain>dB` filter in
///   the shared audio chain, so preview mix and export apply the
///   identical gain (preview = export, labelled in the sheet).
///   Per-clip (clip properties) and per-project (project
///   properties, final-mix gain) targets: -14 streaming / -16
///   podcast / -23 broadcast LUFS. A target without a measurement
///   applies nothing and warns — never a guessed gain.
/// - **Extract**: a video clip's audio window rendered to a WAV
///   (trim/speed/reverse honoured) and placed on the audio track;
///   see EditorController.extractSelectedAudio.
///
/// No AI anywhere: peaks are PCM maths, loudness is FFmpeg's
/// EBU R128 `loudnorm` measurement, extraction is a decode.

/// Peaks resolution painted on timeline clips.
const int waveformBucketsPerSecond = 50;

/// Decode rate for peak extraction: plenty for 50 buckets/s
/// (160 samples per bucket) and cheap on long files.
const int waveformSampleRate = 8000;

/// Min/max peaks for one media file, values in -1..1.
class WaveformPeaks {
  WaveformPeaks({
    required this.mins,
    required this.maxs,
    this.bucketsPerSecond = waveformBucketsPerSecond,
  }) : assert(mins.length == maxs.length);

  final List<double> mins;
  final List<double> maxs;
  final int bucketsPerSecond;

  int get bucketCount => mins.length;
  double get durationSeconds => bucketCount / bucketsPerSecond;
  bool get isEmpty => bucketCount == 0;

  /// Largest absolute peak (0 for silence/empty).
  double get peak {
    var p = 0.0;
    for (var i = 0; i < bucketCount; i++) {
      p = math.max(p, math.max(maxs[i], -mins[i]));
    }
    return p;
  }

  /// The peaks a clip actually plays: source window
  /// [sourceIn]..[sourceIn]+[sourceDuration], reversed when the
  /// clip is reversed. Freeze frames (zero source span) and empty
  /// windows return empty peaks — the timeline paints nothing
  /// rather than inventing a waveform for held silence.
  WaveformPeaks sliceForClip({
    required Duration sourceIn,
    required Duration sourceDuration,
    bool reversed = false,
  }) {
    if (isEmpty || sourceDuration <= Duration.zero) {
      return WaveformPeaks(
        mins: const [],
        maxs: const [],
        bucketsPerSecond: bucketsPerSecond,
      );
    }
    final startBucket = (sourceIn.inMicroseconds / 1e6 * bucketsPerSecond)
        .floor()
        .clamp(0, bucketCount);
    final endBucket =
        ((sourceIn + sourceDuration).inMicroseconds / 1e6 * bucketsPerSecond)
            .ceil()
            .clamp(startBucket, bucketCount);
    final sliceMins = mins.sublist(startBucket, endBucket);
    final sliceMaxs = maxs.sublist(startBucket, endBucket);
    if (!reversed) {
      return WaveformPeaks(
        mins: sliceMins,
        maxs: sliceMaxs,
        bucketsPerSecond: bucketsPerSecond,
      );
    }
    return WaveformPeaks(
      mins: sliceMins.reversed.toList(),
      maxs: sliceMaxs.reversed.toList(),
      bucketsPerSecond: bucketsPerSecond,
    );
  }

  Map<String, Object?> toJson() => {
    'v': 1,
    'bucketsPerSecond': bucketsPerSecond,
    'mins': [for (final v in mins) double.parse(v.toStringAsFixed(4))],
    'maxs': [for (final v in maxs) double.parse(v.toStringAsFixed(4))],
  };

  /// Parses a cache file; null when corrupt/shape-mismatched so the
  /// caller regenerates instead of painting wrong peaks.
  static WaveformPeaks? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final bps = raw['bucketsPerSecond'];
    final minsRaw = raw['mins'];
    final maxsRaw = raw['maxs'];
    if (bps is! num || minsRaw is! List || maxsRaw is! List) return null;
    if (minsRaw.length != maxsRaw.length) return null;
    List<double>? values(List<Object?> list) {
      final out = <double>[];
      for (final v in list) {
        if (v is! num || v < -1.01 || v > 1.01) return null;
        out.add(v.toDouble().clamp(-1.0, 1.0));
      }
      return out;
    }

    final mins = values(minsRaw.cast<Object?>());
    final maxs = values(maxsRaw.cast<Object?>());
    if (mins == null || maxs == null) return null;
    return WaveformPeaks(mins: mins, maxs: maxs, bucketsPerSecond: bps.toInt());
  }
}

/// Reduces mono s16le [pcm] to min/max peaks. A trailing partial
/// bucket is kept (short clips still get a waveform); a trailing
/// odd byte is ignored.
WaveformPeaks peaksFromPcm16(
  Uint8List pcm, {
  int sampleRate = waveformSampleRate,
  int bucketsPerSecond = waveformBucketsPerSecond,
}) {
  final samplesPerBucket = math.max(1, sampleRate ~/ bucketsPerSecond);
  final sampleCount = pcm.length ~/ 2;
  final bucketCount = (sampleCount + samplesPerBucket - 1) ~/ samplesPerBucket;
  final mins = List<double>.filled(bucketCount, 0);
  final maxs = List<double>.filled(bucketCount, 0);
  final data = ByteData.sublistView(pcm);
  for (var bucket = 0; bucket < bucketCount; bucket++) {
    var lo = 0.0;
    var hi = 0.0;
    final start = bucket * samplesPerBucket;
    final end = math.min(sampleCount, start + samplesPerBucket);
    for (var i = start; i < end; i++) {
      final v = data.getInt16(i * 2, Endian.little) / 32768.0;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    mins[bucket] = lo;
    maxs[bucket] = hi;
  }
  return WaveformPeaks(
    mins: mins,
    maxs: maxs,
    bucketsPerSecond: bucketsPerSecond,
  );
}

/// FFmpeg args decoding [source]'s first audio stream to raw mono
/// PCM at [outputPcm] for [peaksFromPcm16]. Raw s16le needs no
/// muxer beyond the pinned build's allowlist.
List<String> waveformDecodeArgs(String source, String outputPcm) => [
  '-y',
  '-v',
  'error',
  '-i',
  source,
  '-map',
  '0:a:0',
  '-vn',
  '-ac',
  '1',
  '-ar',
  '$waveformSampleRate',
  '-c:a',
  'pcm_s16le',
  '-f',
  's16le',
  outputPcm,
];

/// Sampled-content SHA-256 of [file]: size plus head/middle/tail
/// 64 KiB chunks (the proxy cache's documented trade-off — a full
/// hash of a multi-GB clip would stall import; a changed source
/// still lands on a different key in practice).
Future<String> waveformContentHash(File file) async {
  final length = await file.length();
  final raf = await file.open();
  try {
    const chunk = 64 * 1024;
    final parts = <int>[...utf8.encode('tongcut-waveform-v1:$length:')];
    Future<void> addChunk(int offset) async {
      if (offset < 0 || offset >= length) return;
      await raf.setPosition(offset);
      parts.addAll(await raf.read(math.min(chunk, length - offset)));
    }

    await addChunk(0);
    await addChunk(length ~/ 2 - chunk ~/ 2);
    await addChunk(length - chunk);
    return assets.sha256Hex(parts);
  } finally {
    await raf.close();
  }
}

/// Lifecycle of one media file's waveform in the app.
enum WaveformStatus { generating, ready, failed }

/// Observable waveform state for one media id.
class WaveformEntry {
  WaveformEntry(this.mediaId);

  final String mediaId;
  WaveformStatus status = WaveformStatus.generating;
  WaveformPeaks? peaks;

  /// Honest failure reason (status failed) or cache note.
  String? message;

  bool get isReady => status == WaveformStatus.ready && peaks != null;
}

/// Runs FFmpeg [args] to completion; completes with the exit code
/// or throws. EditorController wires this to the MediaGateway so
/// every platform runs its bundled LGPL build.
typedef FfmpegRunner = Future<int> Function(List<String> args);

/// Generates + caches waveform peaks per media id.
///
/// Cache files live in [cacheDir] as `<content-hash>.wave.json`
/// (inside the Settings cache-clear scope in the app). Generation
/// decodes to a `.part` PCM beside the cache entry and only
/// promotes validated peaks; failure records the reason and the
/// timeline shows it instead of a fake waveform.
class WaveformStore {
  WaveformStore({
    required this.cacheDir,
    required this.runFfmpeg,
    this.onChanged,
  });

  final Directory cacheDir;
  final FfmpegRunner runFfmpeg;
  final void Function()? onChanged;

  final Map<String, WaveformEntry> _entries = {};
  final Map<String, Future<WaveformEntry>> _inFlight = {};

  Map<String, WaveformEntry> get entries => Map.unmodifiable(_entries);
  WaveformEntry? entryFor(String mediaId) => _entries[mediaId];

  /// Ensures peaks for [mediaId] from [sourcePath] (idempotent;
  /// concurrent calls share one generation).
  Future<WaveformEntry> ensure(String mediaId, String sourcePath) {
    final existing = _entries[mediaId];
    if (existing != null && existing.status != WaveformStatus.failed) {
      return Future.value(existing);
    }
    return _inFlight.putIfAbsent(mediaId, () async {
      try {
        return await _generate(mediaId, sourcePath);
      } finally {
        _inFlight.remove(mediaId);
      }
    });
  }

  Future<WaveformEntry> _generate(String mediaId, String sourcePath) async {
    final entry = WaveformEntry(mediaId);
    _entries[mediaId] = entry;
    onChanged?.call();
    try {
      final source = File(sourcePath);
      if (!await source.exists()) {
        entry.status = WaveformStatus.failed;
        entry.message = 'source file not found';
        return entry;
      }
      final hash = await waveformContentHash(source);
      await cacheDir.create(recursive: true);
      final cacheFile = File('${cacheDir.path}/$hash.wave.json');
      if (await cacheFile.exists()) {
        final cached = WaveformPeaks.fromJson(
          jsonDecode(await cacheFile.readAsString()),
        );
        if (cached != null && !cached.isEmpty) {
          entry.peaks = cached;
          entry.status = WaveformStatus.ready;
          entry.message = 'from cache';
          return entry;
        }
        // Corrupt cache: regenerate below, never paint it.
      }
      final pcmPath = '${cacheDir.path}/$hash.pcm.part';
      final code = await runFfmpeg(waveformDecodeArgs(sourcePath, pcmPath));
      final pcmFile = File(pcmPath);
      if (code != 0 || !await pcmFile.exists()) {
        entry.status = WaveformStatus.failed;
        entry.message = 'FFmpeg could not decode audio (exit $code)';
        if (await pcmFile.exists()) await pcmFile.delete();
        return entry;
      }
      final peaks = peaksFromPcm16(await pcmFile.readAsBytes());
      await pcmFile.delete();
      if (peaks.isEmpty) {
        entry.status = WaveformStatus.failed;
        entry.message = 'no audio samples decoded';
        return entry;
      }
      entry.peaks = peaks;
      entry.status = WaveformStatus.ready;
      // Promote via temp + rename so a crash cannot leave a
      // truncated cache file that looks complete.
      final temp = File('${cacheFile.path}.tmp');
      await temp.writeAsString(jsonEncode(peaks.toJson()), flush: true);
      await temp.rename(cacheFile.path);
      return entry;
    } on Object catch (e) {
      entry.status = WaveformStatus.failed;
      entry.message = '$e';
      return entry;
    } finally {
      onChanged?.call();
    }
  }
}

// --- Loudness ---------------------------------------------------------

/// Loudness targets offered in the Audio sheet (LUFS integrated).
const loudnessTargets = <({double lufs, String label})>[
  (lufs: -14, label: 'Streaming -14 LUFS'),
  (lufs: -16, label: 'Podcast -16 LUFS'),
  (lufs: -23, label: 'Broadcast -23 LUFS'),
];

/// True-peak ceiling the applied gain never crosses (dBTP).
const double loudnessTruePeakCeilingDb = -1;

/// One `loudnorm` analysis-pass measurement.
class LoudnessMeasurement {
  const LoudnessMeasurement({
    required this.integratedLufs,
    required this.truePeakDb,
    required this.loudnessRange,
    required this.thresholdLufs,
  });

  final double integratedLufs;
  final double truePeakDb;
  final double loudnessRange;
  final double thresholdLufs;

  /// Exact linear gain to [targetLufs], capped so the true peak
  /// stays at/under [loudnessTruePeakCeilingDb] and clamped to a
  /// sane ±24 dB (a near-silent clip must not get +60 dB of hiss).
  double gainDbFor(double targetLufs) {
    final wanted = targetLufs - integratedLufs;
    final peakCap = loudnessTruePeakCeilingDb - truePeakDb;
    return math.min(wanted, peakCap).clamp(-24.0, 24.0).toDouble();
  }
}

/// FFmpeg args for the loudnorm analysis pass over [source]
/// (optionally the [start]..[start]+[duration] window a clip
/// plays). Measurement JSON is printed to stderr
/// (`print_format=json`); audio itself goes to the null muxer.
List<String> loudnormMeasureArgs(
  String source, {
  Duration? start,
  Duration? duration,
  double targetLufs = -14,
}) => [
  '-hide_banner',
  '-nostats',
  '-i',
  source,
  '-map',
  '0:a:0',
  '-vn',
  '-af',
  [
    if (start != null && start > Duration.zero)
      'atrim=start=${_sec(start)}${duration == null ? '' : ':end=${_sec(start + duration)}'},asetpts=PTS-STARTPTS',
    'loudnorm=I=${_num(targetLufs)}:TP=$loudnessTruePeakCeilingDb'
        ':LRA=11:print_format=json',
  ].join(','),
  '-f',
  'null',
  '-',
];

/// Parses the loudnorm measurement JSON out of FFmpeg [stderr].
/// Null when absent/incomplete (silent or undecodable audio) so
/// callers fail honestly instead of applying a guessed gain.
LoudnessMeasurement? parseLoudnormMeasurement(String stderr) {
  final start = stderr.lastIndexOf('{');
  final end = stderr.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(stderr.substring(start, end + 1));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final map = decoded;
  double? field(String name) {
    final raw = map[name];
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw);
    return null;
  }

  final integrated = field('input_i');
  final truePeak = field('input_tp');
  if (integrated == null || truePeak == null) return null;
  // loudnorm reports -inf for silence; that is not a measurement
  // a gain can be derived from.
  if (!integrated.isFinite || !truePeak.isFinite) return null;
  return LoudnessMeasurement(
    integratedLufs: integrated,
    truePeakDb: truePeak,
    loudnessRange: field('input_lra') ?? 0,
    thresholdLufs: field('input_thresh') ?? integrated,
  );
}

double? _propNumOrNull(Map<String, Object?> properties, String key) {
  final value = properties[key];
  return value is num ? value.toDouble() : null;
}

/// Loudness target (LUFS) stored on [clip], if any.
double? clipLoudnessTargetLufs(core.Clip clip) =>
    _propNumOrNull(clip.properties, 'loudnessTargetLufs');

/// Measured gain (dB) stored on [clip] after a loudnorm pass.
double? clipLoudnessGainDb(core.Clip clip) =>
    _propNumOrNull(clip.properties, 'loudnessGainDb');

/// True when [clip] has a target but no measurement yet: nothing
/// is applied and planners warn instead of guessing.
bool clipLoudnessNeedsMeasure(core.Clip clip) =>
    clipLoudnessTargetLufs(clip) != null && clipLoudnessGainDb(clip) == null;

/// The shared-chain filter applying [clip]'s measured loudness
/// gain, or null when unset/unmeasured/zero. Identical string in
/// preview mix and export (both compile through audio_fx.dart).
String? clipLoudnessFilter(core.Clip clip) {
  final gain = clipLoudnessGainDb(clip);
  if (gain == null || gain == 0) return null;
  return 'volume=${_num(gain)}dB';
}

/// Project loudness target (LUFS) from project properties.
double? projectLoudnessTargetLufs(core.Project project) =>
    _propNumOrNull(project.properties, 'loudnessTargetLufs');

/// Measured project gain (dB) applied to the final mix.
double? projectLoudnessGainDb(core.Project project) =>
    _propNumOrNull(project.properties, 'loudnessGainDb');

/// True when the project has a target but no measurement yet.
bool projectLoudnessNeedsMeasure(core.Project project) =>
    projectLoudnessTargetLufs(project) != null &&
    projectLoudnessGainDb(project) == null;

/// Final-mix filter for the project loudness gain, or null.
String? projectLoudnessFilter(core.Project project) {
  final gain = projectLoudnessGainDb(project);
  if (gain == null || gain == 0) return null;
  return 'volume=${_num(gain)}dB';
}

// --- Extract ----------------------------------------------------------

String _atempoChain(double speed) {
  final parts = <String>[];
  var remaining = speed;
  while (remaining < 0.5) {
    parts.add('atempo=0.5');
    remaining /= 0.5;
  }
  while (remaining > 100) {
    parts.add('atempo=100');
    remaining /= 100;
  }
  parts.add('atempo=${_num(remaining)}');
  return parts.join(',');
}

/// FFmpeg args rendering [source]'s audio window to a WAV file:
/// the exact span a clip plays ([sourceIn] + [sourceDuration] of
/// source), reversed/speed-adjusted so the extracted file's
/// duration matches the clip's timeline duration. Volume/fades/EQ
/// are NOT baked in — the extracted clip inherits those editable
/// properties instead.
List<String> extractAudioArgs({
  required String source,
  required String outputWav,
  required Duration sourceIn,
  required Duration sourceDuration,
  double speed = 1.0,
  bool reversed = false,
  StoredSpeedCurve? speedCurve,
}) {
  // Chunked areverse (bounded memory), then segmented atempo
  // for a variable curve / one atempo chain for constant speed
  // — the identical retime export and preview audio apply.
  final chains = <String>[
    '[0:a]atrim=start=${_sec(sourceIn)}'
        ':end=${_sec(sourceIn + sourceDuration)},asetpts=PTS-STARTPTS'
        '[extractin]',
  ];
  var current = 'extractin';
  if (reversed) {
    chains.addAll(
      chunkedReverseChains(
        inputLabel: current,
        outputLabel: 'extractrev',
        scratchPrefix: 'extractrevx',
        durationSeconds: sourceDuration.inMicroseconds / 1e6,
        audio: true,
      ),
    );
    current = 'extractrev';
  }
  if (speedCurve != null && !speedCurve.isConstant) {
    chains.addAll(
      variableSpeedAudioChains(
        stored: speedCurve,
        inputLabel: current,
        outputLabel: 'extractspeed',
        scratchPrefix: 'extractspeedx',
      ),
    );
    current = 'extractspeed';
  } else if (speed != 1.0) {
    chains.add('[$current]${_atempoChain(speed)}[extracttempo]');
    current = 'extracttempo';
  }
  chains.add(
    '[$current]aresample=48000,aformat=channel_layouts=stereo[extractout]',
  );
  return [
    '-y',
    '-v',
    'error',
    '-i',
    source,
    '-filter_complex',
    chains.join(';'),
    '-map',
    '[extractout]',
    '-vn',
    '-c:a',
    'pcm_s16le',
    '-ar',
    '48000',
    '-ac',
    '2',
    outputWav,
  ];
}

String _num(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  return v
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

String _sec(Duration d) => _num(d.inMicroseconds / 1e6);
