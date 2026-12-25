import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

/// Turns a [core.Project] timeline into one FFmpeg export command
/// (I1 integration).
///
/// Every video-track clip becomes a tongcut_render [RenderGraph] —
/// the same graph the preview descriptor is built from, so preview
/// and export share one compiler (preview = export by construction).
/// Per-clip filtergraphs are remapped to their input index and joined
/// with `concat`; gaps on the timeline become black + silence
/// segments so clip start times are honoured, and clips without an
/// audio stream get a silence segment so concat stays A/V aligned.
///
/// Honest limits of this slice: only the first video track is
/// composited. Overlay/text/sticker/audio-track clips are reported in
/// [ExportPlan.warnings], never silently dropped.
class ExportPlan {
  const ExportPlan({
    required this.args,
    required this.duration,
    required this.warnings,
    required this.graphHashes,
  });

  /// FFmpeg arguments (excluding the binary name), ending with the
  /// temp output path. Promotion to the final path is the caller's
  /// job, only after success (no partial file in the gallery).
  final List<String> args;

  /// Timeline duration being exported (for progress reporting).
  final Duration duration;

  /// Things the user should know before exporting.
  final List<String> warnings;

  /// Render-graph hash per exported clip, in timeline order. The
  /// preview descriptor for a clip carries the same hash.
  final List<String> graphHashes;
}

/// Builds the render graph for one clip. Shared by preview and export
/// so both compile the identical graph.
RenderGraph graphForClip({
  required core.Project project,
  required core.Clip clip,
  required media.ProbedMediaAsset asset,
  required int canvasWidth,
  required int canvasHeight,
}) {
  final nodes = <EffectNode>[];
  final filterName = clip.properties['filter'];
  if (filterName is String && filterName.isNotEmpty) {
    nodes.add(FilterPresetNode(preset: FilterPreset.byName(filterName)));
  }
  final scale = clip.baseValues[core.KeyframeProperty.scale] ?? 1.0;
  final rotation = clip.baseValues[core.KeyframeProperty.rotation] ?? 0.0;
  final opacity = clip.baseValues[core.KeyframeProperty.opacity] ?? 1.0;
  if (scale != 1.0 || rotation != 0.0 || opacity != 1.0) {
    nodes.add(
      TransformNode(scale: scale, rotationDegrees: rotation, opacity: opacity),
    );
  }
  final volume = clip.baseValues[core.KeyframeProperty.volume] ?? 1.0;
  if (volume != 1.0) {
    nodes.add(AudioNode(volume: volume));
  }
  return RenderGraph(
    source: SourceClip(
      inputPath: asset.uri,
      width: asset.probe.displayWidth ?? project.canvas.width,
      height: asset.probe.displayHeight ?? project.canvas.height,
      // The graph reads source media; clip speed is applied as a
      // timestamp scale in the planner (see _speedFilters).
      duration: clip.freezeFrame ? clip.duration : clip.sourceDuration,
      sourceIn: clip.sourceIn,
      hasAudio: asset.probe.hasAudio,
      fps: asset.probe.video?.fps ?? project.fps.toDouble(),
    ),
    canvas: RenderCanvas(
      width: canvasWidth,
      height: canvasHeight,
      backgroundColorArgb: project.canvas.backgroundColorArgb,
    ),
    nodes: nodes,
  );
}

/// `atempo` only accepts 0.5..100 per instance; chain for slower.
String _atempoChain(double speed) {
  final parts = <String>[];
  var remaining = speed;
  while (remaining < 0.5) {
    parts.add('atempo=0.5');
    remaining /= 0.5;
  }
  parts.add('atempo=${formatFilterNumber(remaining)}');
  return parts.join(',');
}

/// Plans an export of [project] at [preset] to [tempOutputPath].
///
/// [bin] is the probed media bin keyed by media id. Throws
/// [StateError] with a user-readable message when there is nothing
/// exportable (empty video track, missing media).
ExportPlan planExport({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required ExportPreset preset,
  required String tempOutputPath,

  /// Exact FFmpeg encoder name to use instead of the preset's LGPL
  /// software fallback — e.g. `h264_mediacodec` on Android, whose
  /// bundled build ships MediaCodec encoders and no libopenh264.
  /// Null keeps the preset encoder (desktop).
  String? videoEncoderOverride,
}) {
  final width = preset.width;
  final height = preset.height;
  if (width == null || height == null) {
    throw StateError('Audio-only export is not wired in I1 yet.');
  }
  core.Track? videoTrack;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video) {
      videoTrack = track;
      break;
    }
  }
  final clips = videoTrack?.clips ?? const <core.Clip>[];
  if (clips.isEmpty) {
    throw StateError(
      'Nothing to export yet — import a clip onto the video track first.',
    );
  }

  final warnings = <String>[];
  for (final track in project.timeline.tracks) {
    if (track.id == videoTrack!.id || track.clips.isEmpty) continue;
    warnings.add(
      '${track.name.isEmpty ? track.type.name : track.name} track '
      '(${track.clips.length} clip(s)) is not composited into export '
      'in this build yet.',
    );
  }
  if (videoTrack!.muted) {
    warnings.add('Video track is muted; export audio will be silent.');
  }

  final inputArgs = <String>[];
  final chains = <String>[];
  final graphHashes = <String>[];
  var segment = 0;
  var cursor = Duration.zero;

  String seconds(Duration d) => formatFilterNumber(d.inMicroseconds / 1e6);

  void addGap(Duration gap) {
    if (gap <= Duration.zero) return;
    chains.add(
      'color=c=black:s=${width}x$height:r=${project.fps}'
      ':d=${seconds(gap)},setsar=1,format=yuv420p,fps=${project.fps}'
      '[v$segment]',
    );
    chains.add(
      'anullsrc=channel_layout=stereo:sample_rate=48000'
      ',atrim=0:${seconds(gap)},asetpts=PTS-STARTPTS[a$segment]',
    );
    segment++;
  }

  for (final clip in clips) {
    if (clip.start > cursor) addGap(clip.start - cursor);
    final asset = clip.mediaId == null ? null : bin[clip.mediaId];
    if (asset == null) {
      throw StateError(
        'Clip "${clip.label}" references media that is not in the '
        'media bin (broken link). Re-import it before exporting.',
      );
    }
    final inputIndex = segment; // one input per non-gap segment below
    // Inputs are appended in segment order; gaps use lavfi sources
    // inside the filtergraph and consume no input. Track the real
    // input index separately from the segment index.
    final realInputIndex = inputArgs.where((a) => a == '-i').length;
    if (asset.kind == media.MediaKind.image) {
      inputArgs.addAll([
        '-loop',
        '1',
        '-t',
        seconds(clip.duration),
        '-i',
        asset.uri,
      ]);
    } else {
      inputArgs.addAll(['-i', asset.uri]);
    }
    assert(inputIndex >= realInputIndex);

    final graph = graphForClip(
      project: project,
      clip: clip,
      asset: asset,
      canvasWidth: width,
      canvasHeight: height,
    );
    graphHashes.add(graph.graphHash);
    final compiled = compileGraph(graph, RenderTarget(width, height));

    var filter = compiled.filterComplex
        .replaceAll('[0:v]', '[$realInputIndex:v]')
        .replaceAll('[0:a]', '[$realInputIndex:a]')
        .replaceAll('[fg]', '[fg$segment]')
        .replaceAll('[bg]', '[bg$segment]');
    if (clip.speed != 1.0 && !clip.freezeFrame) {
      filter = filter.replaceFirst(
        'setpts=PTS-STARTPTS',
        'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}',
      );
    }
    if (videoTrack.muted && compiled.audioLabel != null) {
      filter = filter.replaceFirst(
        'asetpts=PTS-STARTPTS',
        'asetpts=PTS-STARTPTS,volume=0',
      );
    }
    filter = filter.replaceAll('[vout]', ',fps=${project.fps}[v$segment]');
    if (compiled.audioLabel != null) {
      final speedAudio = (clip.speed != 1.0 && !clip.freezeFrame)
          ? ',${_atempoChain(clip.speed)}'
          : '';
      filter = filter.replaceAll(
        '[aout]',
        '$speedAudio,aresample=48000[a$segment]',
      );
    } else {
      chains.add(
        'anullsrc=channel_layout=stereo:sample_rate=48000'
        ',atrim=0:${seconds(clip.duration)},asetpts=PTS-STARTPTS'
        '[a$segment]',
      );
    }
    chains.add(filter);
    segment++;
    cursor = clip.end;
  }

  final concatInputs = [for (var i = 0; i < segment; i++) '[v$i][a$i]'].join();
  chains.add('${concatInputs}concat=n=$segment:v=1:a=1[vfinal][afinal]');

  final args = <String>[
    '-y',
    ...inputArgs,
    '-filter_complex', chains.join(';'),
    '-map', '[vfinal]',
    '-map', '[afinal]',
    '-c:v', videoEncoderOverride ?? preset.videoCodec.softwareEncoder,
    '-b:v', '${preset.videoBitrateKbps}k',
    '-maxrate', '${preset.videoBitrateKbps}k',
    '-bufsize', '${preset.videoBitrateKbps * 2}k',
    '-pix_fmt', 'yuv420p',
    '-r', '${preset.fps}',
    if (preset.videoCodec == VideoCodec.h265) ...['-tag:v', 'hvc1'],
    '-c:a', 'aac',
    '-b:a', '${preset.audioBitrateKbps}k',
    '-ar', '${preset.audioSampleRate}',
    '-ac', '${preset.audioChannels}',
    '-movflags', '+faststart',
    // Temp path ends in .part (job queue rule), so name the muxer.
    '-f', preset.container.extension == 'mov' ? 'mov' : 'mp4',
    tempOutputPath,
  ];

  return ExportPlan(
    args: args,
    duration: cursor,
    warnings: warnings,
    graphHashes: graphHashes,
  );
}

/// Export preset matching the project canvas shape at [tier].
ExportPreset presetForCanvas(
  core.CanvasSettings canvas, {
  ResolutionTier tier = ResolutionTier.p720,
  int fps = 30,
}) {
  final size = canvas.aspectRatio < 0.8
      ? PlatformSize.vertical916
      : canvas.aspectRatio > 1.25
      ? PlatformSize.landscape169
      : PlatformSize.square11;
  // Exact canvas aspect at the tier's short side (even dimensions),
  // so 4:5 and custom canvases export at their real shape.
  final shortSide = tier.shortSide;
  int even(double v) => (v / 2).round() * 2;
  final int width;
  final int height;
  if (canvas.width <= canvas.height) {
    width = shortSide;
    height = even(shortSide * canvas.height / canvas.width);
  } else {
    height = shortSide;
    width = even(shortSide * canvas.width / canvas.height);
  }
  return ExportPreset(
    id: 'canvas-${tier.label}',
    label: '${tier.label} ${width}x$height',
    tier: tier,
    size: size,
    fps: fps.clamp(kMinFps, kMaxFps),
    widthOverride: width,
    heightOverride: height,
  );
}
