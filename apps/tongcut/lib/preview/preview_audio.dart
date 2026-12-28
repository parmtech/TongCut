import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_media/tongcut_media.dart' as media;

import 'package:tongcut_render/tongcut_render.dart' show chunkedReverseChains;

import '../editor/audio_depth2.dart';
import '../editor/audio_fx.dart';
import '../editor/layer_animation.dart';
import '../editor/motion_edit.dart'
    show StoredSpeedCurve, speedCurveForClip, variableSpeedAudioChains;

/// Preview audio playback (M1).
///
/// The editor playhead is the master clock. On play (and on seek or
/// an edit while playing) the audible mix from the playhead to the
/// end of the timeline is rendered once with the same FFmpeg the
/// export uses, applying the same rules as the export planner:
/// hidden / muted / solo-excluded tracks are silent, clip volume
/// (base value + volume keyframes with easing), `fadeInMs` /
/// `fadeOutMs` fades (linear or smooth `fadeCurve`), the N4e
/// per-clip chain (EQ, `afftdn` noise reduction, voice effects)
/// and sidechain ducking — all compiled by the same audio_fx.dart
/// the export planner uses — source trim, speed (`atempo`, or
/// segmented atempo through a variable curve, exact at slice
/// boundaries) and reversed clips (chunked `areverse`, then the
/// curve in playback order) are honoured, and every clip is
/// delayed to its timeline position and mixed with
/// `amix=normalize=0` so levels are preserved. The rendered WAV is
/// then played by a [PreviewAudioPlayer]; the playhead timer only
/// starts once playback has started, so audio and playhead start
/// together instead of drifting by the render time.
///
/// Honest limits: this is a rendered-mix preview, not a realtime
/// audio engine. Starting/seeking re-renders the remaining mix
/// (a moment on long timelines), there is no scrub audio, no
/// per-sample playhead correction after start (the 250 ms playhead
/// timer and the player clock can drift slightly on long plays),
/// freeze-frame clips are silent, and clips whose media is missing
/// from the bin or has no audio stream are skipped with a warning.
/// Desktop playback uses an OS player found on PATH; if none is
/// available the preview says so and plays silently.
class PreviewAudioSegment {
  const PreviewAudioSegment({
    required this.trackId,
    required this.clipId,
    required this.label,
    required this.trackType,
    required this.start,
    required this.end,
    required this.clipLocalStart,
    required this.gainAtStart,
  });

  final String trackId;
  final String clipId;
  final String label;
  final core.TrackType trackType;

  /// Timeline span actually rendered (clipped to the playhead).
  final Duration start;
  final Duration end;

  /// Offset into the clip where rendering starts (0 unless the
  /// playhead was inside the clip).
  final Duration clipLocalStart;

  /// Volume x fade gain at [start] (what the mix applies there).
  final double gainAtStart;
}

class PreviewAudioPlan {
  const PreviewAudioPlan({
    required this.from,
    required this.duration,
    required this.segments,
    required this.warnings,
    required this.args,
    required this.outputPath,
  });

  /// Playhead position the mix starts at.
  final Duration from;

  /// Length of the rendered mix (timeline end - [from]).
  final Duration duration;
  final List<PreviewAudioSegment> segments;
  final List<String> warnings;

  /// FFmpeg args (excluding binary) rendering the mix WAV to
  /// [outputPath]. Empty when [isSilent].
  final List<String> args;
  final String outputPath;

  bool get isSilent => segments.isEmpty;
}

/// Gain (volume keyframes/base x fades) of [clip] at clip-local
/// [localTime]. Mirrors the export planner: base volume from
/// `KeyframeProperty.volume`, fades from the `fadeInMs` /
/// `fadeOutMs` clip properties shaped by `fadeCurve` (`tri`
/// linear, `qsin` quarter-sine — FFmpeg afade's own curves).
/// Overlapping fades multiply. EQ/noise/voice/ducking are not
/// gain, so they are not folded in here.
double previewClipGainAt(core.Clip clip, Duration localTime) {
  var gain = clip.valueAt(core.KeyframeProperty.volume, localTime);
  // Measured loudness gain is part of the audible gain (the same
  // volume=<gain>dB the mix chain applies).
  final loudnessDb = clipLoudnessGainDb(clip);
  if (loudnessDb != null) {
    gain *= math.pow(10, loudnessDb / 20).toDouble();
  }
  final fadeInMs = _propNum(clip, 'fadeInMs', 0);
  final fadeOutMs = _propNum(clip, 'fadeOutMs', 0);
  final localMs = localTime.inMicroseconds / 1000;
  final curve = fadeCurveOf(clip);
  if (fadeInMs > 0 && localMs < fadeInMs) {
    gain *= fadeCurveGain(curve, localMs / fadeInMs);
  }
  final remainingMs = clip.duration.inMicroseconds / 1000 - localMs;
  if (fadeOutMs > 0 && remainingMs < fadeOutMs) {
    gain *= fadeCurveGain(curve, remainingMs / fadeOutMs);
  }
  // Layer animation opacity = volume envelope (export mix
  // applies the identical expression).
  final anim = layerAnimationForClipOrNone(clip);
  if (anim.isActive) {
    gain *= evaluateLayerAnimation(anim, clip.duration, localTime).opacity;
  }
  return gain;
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

String _sec(Duration d) => _num(d.inMicroseconds / 1e6);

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

/// FFmpeg volume filter for [clip] rendered from clip-local
/// [localStart]: a constant when gain never changes, otherwise a
/// per-frame expression in `t` (seconds into the rendered segment)
/// evaluating volume keyframes (with easing) x fades at
/// clip-local time `t + localStart`. Commas are escaped for the
/// filtergraph, matching tongcut_export's VolumeEnvelope.
String _volumeFilter(core.Clip clip, Duration localStart) {
  final fadeInMs = _propNum(clip, 'fadeInMs', 0);
  final fadeOutMs = _propNum(clip, 'fadeOutMs', 0);
  final track = clip.keyframeTracks[core.KeyframeProperty.volume];
  final hasKeyframes = track != null && track.keyframes.isNotEmpty;
  final anim = layerAnimationForClipOrNone(clip);
  if (!hasKeyframes && fadeInMs <= 0 && fadeOutMs <= 0 && !anim.isActive) {
    final volume = clip.baseValues[core.KeyframeProperty.volume] ?? 1.0;
    return volume == 1.0 ? '' : 'volume=${_num(volume)}';
  }
  // u = clip-local seconds.
  final u = '(t+${_sec(localStart)})';
  String volumeExpr;
  if (!hasKeyframes) {
    volumeExpr = _num(clip.baseValues[core.KeyframeProperty.volume] ?? 1.0);
  } else {
    final kfs = track.keyframes;
    var expr = _num(kfs.last.value);
    for (var i = kfs.length - 1; i >= 1; i--) {
      final a = kfs[i - 1];
      final b = kfs[i];
      final span = (b.time - a.time).inMicroseconds / 1e6;
      final x = '(($u-${_sec(a.time)})/${_num(span)})';
      final eased = switch (a.easingToNext) {
        core.Easing.linear => x,
        core.Easing.easeIn => '($x*$x)',
        core.Easing.easeOut => '(1-(1-$x)*(1-$x))',
        core.Easing.easeInOut =>
          'if(lt($x\\,0.5)\\,2*$x*$x\\,1-((-2*$x+2)*(-2*$x+2))/2)',
        core.Easing.hold => '0',
      };
      final seg = '${_num(a.value)}+(${_num(b.value)}-${_num(a.value)})*$eased';
      expr = 'if(lt($u\\,${_sec(b.time)})\\,$seg\\,$expr)';
    }
    volumeExpr =
        'if(lt($u\\,${_sec(kfs.first.time)})\\,${_num(kfs.first.value)}\\,$expr)';
  }
  var gain = '($volumeExpr)';
  // Fade shape matches export's afade curve: tri = clip(x,0,1),
  // qsin = sin(clip(x,0,1)*pi/2).
  String shaped(String x) => fadeCurveOf(clip) == 'qsin'
      ? 'sin(clip($x\\,0\\,1)*1.570796)'
      : 'clip($x\\,0\\,1)';
  if (fadeInMs > 0) {
    final fadeIn = fadeInMs / 1000;
    gain = '($gain*${shaped('$u/${_num(fadeIn)}')})';
  }
  if (fadeOutMs > 0) {
    final fadeOut = fadeOutMs / 1000;
    final clipSec = clip.duration.inMicroseconds / 1e6;
    gain = '($gain*${shaped('(${_num(clipSec)}-$u)/${_num(fadeOut)}')})';
  }
  if (anim.isActive) {
    // Same opacity expression export emits, commas escaped
    // for this filtergraph context.
    final expr = layerAnimExpressions(
      anim,
      clip.duration,
      localVar: u,
    ).opacity.replaceAll(',', r'\,');
    gain = '($gain*$expr)';
  }
  return "volume='$gain':eval=frame";
}

/// Plans the preview mix from [from] to the timeline end.
/// [bin] resolves clip media ids to probed assets (uri + hasAudio).
PreviewAudioPlan planPreviewAudio({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required Duration from,
  required String outputPath,
}) {
  final total = project.timeline.duration;
  final start = from.isNegative
      ? Duration.zero
      : from > total
      ? total
      : from;
  final duration = total - start;
  final warnings = <String>[];
  final segments = <PreviewAudioSegment>[];
  if (duration <= Duration.zero) {
    return PreviewAudioPlan(
      from: start,
      duration: Duration.zero,
      segments: segments,
      warnings: warnings,
      args: const [],
      outputPath: outputPath,
    );
  }
  // Same solo rule as export: any solo track with clips excludes
  // every non-solo track's audio.
  final solo = project.timeline.tracks.any((t) => t.solo && t.clips.isNotEmpty);
  bool audible(core.Track track) =>
      !track.hidden && !track.muted && !(solo && !track.solo);

  final inputArgs = <String>[];
  final chains = <String>[];
  final labels = <String>[];
  final mixSources = <AudioMixSource>[];
  var inputCount = 0;

  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.text ||
        track.type == core.TrackType.caption ||
        track.type == core.TrackType.effect) {
      continue;
    }
    if (!audible(track)) continue;
    for (final clip in track.clips) {
      if (clip.end <= start || clip.mediaId == null) continue;
      final asset = bin[clip.mediaId];
      if (asset == null) {
        warnings.add(
          'Preview audio: clip "${clip.label}" media is not in the '
          'bin; skipped.',
        );
        continue;
      }
      if (!asset.probe.hasAudio) continue;
      if (clip.freezeFrame) {
        warnings.add(
          'Preview audio: freeze-frame clip "${clip.label}" is silent.',
        );
        continue;
      }
      final segStart = clip.start > start ? clip.start : start;
      final localStart = segStart - clip.start;
      final segDuration = clip.end - segStart;
      final localEnd = localStart + segDuration;
      final inputIndex = inputCount++;
      inputArgs.addAll(['-i', asset.uri]);
      // Speed curve (unreadable curves fall back to the average
      // speed here; export refuses them honestly).
      StoredSpeedCurve? stored;
      try {
        stored = speedCurveForClip(clip);
      } on Object {
        stored = null;
      }
      final variable = stored != null && !stored.isConstant;
      // Source-offset span the segment plays: F(local) through
      // the curve integral, or local*speed at constant speed.
      Duration offsetAt(Duration local) => stored == null
          ? Duration(microseconds: (local.inMicroseconds * clip.speed).round())
          : Duration(
              microseconds:
                  (stored.curve.timelineToSource(
                            local.inMicroseconds / 1e6,
                            stored.sourceSpan.inMicroseconds / 1e6,
                          ) *
                          1e6)
                      .round(),
            );
      final span = stored?.sourceSpan ?? clip.sourceDuration;
      final label = 'pa${labels.length}';
      var current = 'pahead${labels.length}';
      if (clip.reversed) {
        // Chunk-reverse the clip's whole source span, then take
        // the segment: reversed-stream offset u plays source
        // (sourceOut - u), and clip-local t sits at u = F(t).
        chains.add(
          '[$inputIndex:a]'
          'atrim=start=${_sec(clip.sourceIn)}'
          ':end=${_sec(clip.sourceIn + span)},asetpts=PTS-STARTPTS'
          '[$current]',
        );
        final revOut = 'parev${labels.length}';
        chains.addAll(
          chunkedReverseChains(
            inputLabel: current,
            outputLabel: revOut,
            scratchPrefix: 'parev${labels.length}x',
            durationSeconds: span.inMicroseconds / 1e6,
            audio: true,
          ),
        );
        final segOut = 'paseg${labels.length}';
        chains.add(
          '[$revOut]atrim=start=${_sec(offsetAt(localStart))}'
          ':end=${_sec(offsetAt(localEnd))},asetpts=PTS-STARTPTS'
          '[$segOut]',
        );
        current = segOut;
      } else {
        chains.add(
          '[$inputIndex:a]'
          'atrim=start=${_sec(clip.sourceIn + offsetAt(localStart))}'
          ':end=${_sec(clip.sourceIn + offsetAt(localEnd))}'
          ',asetpts=PTS-STARTPTS[$current]',
        );
      }
      if (variable) {
        final speedOut = 'paspeed${labels.length}';
        chains.addAll(
          variableSpeedAudioChains(
            stored: stored,
            inputLabel: current,
            outputLabel: speedOut,
            scratchPrefix: 'paspeed${labels.length}x',
            localStart: localStart,
            localEnd: localEnd,
          ),
        );
        current = speedOut;
      } else if (clip.speed != 1.0) {
        final tempoOut = 'patempo${labels.length}';
        chains.add('[$current]${_atempoChain(clip.speed)}[$tempoOut]');
        current = tempoOut;
      }
      final filters = <String>[];
      final volume = _volumeFilter(clip, localStart);
      if (volume.isNotEmpty) filters.add(volume);
      filters.add('aresample=48000');
      filters.add('aformat=channel_layouts=stereo');
      // N4e: identical EQ/noise/voice chain export inserts here.
      // Seeking into a clip restarts afftdn/echo state at the
      // segment (export runs the whole clip); EQ/pitch are exact.
      filters.addAll(audioFxFilters(clip));
      final delayMs = (segStart - start).inMilliseconds;
      if (delayMs > 0) filters.add('adelay=$delayMs|$delayMs');
      filters.add('apad');
      filters.add('atrim=0:${_sec(duration)}');
      chains.add('[$current]${filters.join(',')}[$label]');
      labels.add(label);
      mixSources.add(AudioMixSource(label, duckAmountDb: duckAmountDbOf(clip)));
      if (clipLoudnessNeedsMeasure(clip)) {
        warnings.add(
          'Preview audio: loudness target on "${clip.label}" is '
          'not measured yet; no loudness gain applied.',
        );
      }
      segments.add(
        PreviewAudioSegment(
          trackId: track.id,
          clipId: clip.id,
          label: clip.label,
          trackType: track.type,
          start: segStart,
          end: clip.end,
          clipLocalStart: localStart,
          gainAtStart: previewClipGainAt(clip, localStart),
        ),
      );
    }
  }

  if (segments.isEmpty) {
    return PreviewAudioPlan(
      from: start,
      duration: duration,
      segments: segments,
      warnings: warnings,
      args: const [],
      outputPath: outputPath,
    );
  }
  if (mixSources.any((s) => s.duckAmountDb > 0) &&
      !mixSources.any((s) => s.duckAmountDb <= 0)) {
    warnings.add(
      'Preview audio: ducking is set but no other audible audio '
      'to duck under; levels unchanged.',
    );
  }
  // Project loudness gain on the final mix — identical filter
  // to export's, so preview loudness matches the exported file.
  final projectLoudness = projectLoudnessFilter(project);
  if (projectLoudnessNeedsMeasure(project)) {
    warnings.add(
      'Preview audio: project loudness target '
      '${projectLoudnessTargetLufs(project)} LUFS is not measured '
      'yet; no loudness gain applied.',
    );
  }
  chains.addAll(
    buildAudioMixChains(
      sources: mixSources,
      outputSuffix: projectLoudness == null ? '[pafinal]' : '[pamixout]',
      prefix: 'pamx',
    ),
  );
  if (projectLoudness != null) {
    chains.add('[pamixout]$projectLoudness[pafinal]');
  }
  return PreviewAudioPlan(
    from: start,
    duration: duration,
    segments: segments,
    warnings: warnings,
    args: [
      '-y',
      '-v',
      'error',
      ...inputArgs,
      '-filter_complex',
      chains.join(';'),
      '-map',
      '[pafinal]',
      '-t',
      _sec(duration),
      '-c:a',
      'pcm_s16le',
      '-ar',
      '48000',
      '-ac',
      '2',
      outputPath,
    ],
    outputPath: outputPath,
  );
}

/// Plays one rendered preview WAV. Implementations must make
/// [stop] idempotent and safe when nothing is playing.
abstract class PreviewAudioPlayer {
  /// Human-readable player name for status reporting.
  String get label;

  /// Starts playing [path] from the beginning. Throws
  /// [PreviewAudioException] when no player is available.
  Future<void> play(String path);

  /// Stops playback (pause/seek/edit/dispose all stop; resuming
  /// re-renders from the current playhead, keeping sync).
  Future<void> stop();
}

class PreviewAudioException implements Exception {
  PreviewAudioException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Android/iOS player over the `au.parmtech.tongcut/preview_audio`
/// channel (Android MediaPlayer, iOS AVAudioPlayer; native code in
/// MainActivity.kt / IosMediaBridge.swift).
class MethodChannelPreviewAudioPlayer implements PreviewAudioPlayer {
  MethodChannelPreviewAudioPlayer([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'au.parmtech.tongcut/preview_audio';
  final MethodChannel _channel;

  @override
  String get label => Platform.isIOS
      ? 'iOS AVAudioPlayer'
      : Platform.isMacOS
      ? 'macOS AVAudioPlayer'
      : 'Android MediaPlayer';

  @override
  Future<void> play(String path) async {
    try {
      await _channel.invokeMethod<void>('play', {'path': path});
    } on PlatformException catch (e) {
      throw PreviewAudioException(
        'Preview audio player failed: ${e.message ?? e.code}',
      );
    } on MissingPluginException {
      throw PreviewAudioException(
        'Preview audio player is not available in this build.',
      );
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException {
      // Stopping a finished player is not an error.
    } on MissingPluginException {
      // Same: nothing was playing through a missing plugin.
    }
  }
}

/// Desktop player: first OS player found on PATH. The rendered mix
/// already carries volume/fades, so the player runs at unity gain;
/// stop kills the process.
class ProcessPreviewAudioPlayer implements PreviewAudioPlayer {
  ProcessPreviewAudioPlayer({List<List<String>>? candidates})
    : _candidates = candidates ?? _defaultCandidates();

  final List<List<String>> _candidates;
  Process? _process;
  String _label = 'desktop player';

  static List<List<String>> _defaultCandidates() {
    if (Platform.isMacOS) {
      return const [
        ['afplay'],
        ['ffplay', '-nodisp', '-autoexit', '-loglevel', 'error'],
      ];
    }
    if (Platform.isWindows) {
      return const [
        ['powershell', '-NoProfile', '-Command'],
        ['ffplay', '-nodisp', '-autoexit', '-loglevel', 'error'],
      ];
    }
    return const [
      ['paplay'],
      ['aplay', '-q'],
      ['ffplay', '-nodisp', '-autoexit', '-loglevel', 'error'],
    ];
  }

  @override
  String get label => _label;

  @override
  Future<void> play(String path) async {
    await stop();
    Object? lastError;
    for (final candidate in _candidates) {
      final exe = candidate.first;
      final args = exe == 'powershell'
          ? [
              ...candidate.skip(1),
              "(New-Object System.Media.SoundPlayer "
                  "'${path.replaceAll("'", "''")}').PlaySync()",
            ]
          : [...candidate.skip(1), path];
      try {
        final process = await Process.start(exe, args);
        _process = process;
        _label = exe;
        // Drain so a chatty player cannot block on a full pipe.
        process.stdout.listen((_) {});
        process.stderr.listen((_) {});
        unawaited(
          process.exitCode.then((_) {
            if (identical(_process, process)) _process = null;
          }),
        );
        return;
      } on ProcessException catch (e) {
        lastError = e;
      }
    }
    throw PreviewAudioException(
      'No desktop audio player found '
      '(${_candidates.map((c) => c.first).join(', ')}); '
      'preview plays silently. $lastError',
    );
  }

  @override
  Future<void> stop() async {
    final process = _process;
    _process = null;
    process?.kill(ProcessSignal.sigkill);
  }
}

/// Silent player used under `flutter test` (FLUTTER_TEST is set by
/// the test runner) so widget/unit tests never spawn real audio
/// processes; tests inject a fake to assert playback calls.
class SilentPreviewAudioPlayer implements PreviewAudioPlayer {
  @override
  String get label => 'silent (test environment)';
  @override
  Future<void> play(String path) async {}
  @override
  Future<void> stop() async {}
}

PreviewAudioPlayer defaultPreviewAudioPlayer() {
  if (Platform.environment['FLUTTER_TEST'] == 'true') {
    return SilentPreviewAudioPlayer();
  }
  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
    return MethodChannelPreviewAudioPlayer();
  }
  return ProcessPreviewAudioPlayer();
}
