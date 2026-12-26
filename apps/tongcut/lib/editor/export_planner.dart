import 'dart:io';
import 'dart:math' as math;

import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

import 'colour_grade.dart';
import 'font_pack.dart';

/// Turns a [core.Project] timeline into one FFmpeg export command
/// (I1 integration, J1 multi-track compositing).
///
/// Every base video-track clip becomes a tongcut_render
/// [RenderGraph] — the same graph the preview descriptor is built
/// from, so preview and export share one compiler (preview = export
/// by construction). Per-clip filtergraphs are remapped to their
/// input index and joined with `concat`; gaps on the timeline
/// become black + silence segments so clip start times are
/// honoured, and clips without an audio stream get a silence
/// segment so concat stays A/V aligned.
///
/// J1 compositing: overlay tracks (and any additional video tracks)
/// are composited over the base in track-list paint order with
/// `overlay` (scale/position/rotation/opacity from clip base
/// values, timed with `enable=between(t,...)`), text/caption
/// tracks are drawn with `drawtext`, sticker clips with media
/// composite like overlays, media-less own stickers (word/symbol
/// content in clip text) are drawn with `drawtext`, effect-range
/// clips apply timeline-enabled blur/denoise/colour-preset filters
/// to the whole frame for their range, and audio-track clips (plus
/// overlay clip audio) are delayed to their timeline position and
/// mixed over the base audio with `amix` (normalize=0, levels
/// preserved). Muted/hidden tracks are skipped with a warning;
/// when any audio track is solo, non-solo audio is excluded with a
/// warning. Unknown effects and content-less stickers are reported
/// in [ExportPlan.warnings], never silently dropped.
///
/// Clip property conventions read here (JSON-safe, round-trip the
/// project format): `filter` (preset name), `blurSigma` (gblur
/// sigma px), `denoise` (nlmeans strength), `fadeInMs`/`fadeOutMs`
/// (audio fades), `textX`/`textY` (fractions of canvas),
/// `fontSizeFraction`, `textColorArgb`, `fontFile`, `fontId`
/// (bundled OFL pack id, see font_pack.dart), `fontBold`, `textBox`,
/// `stickerId` (own catalogue id; the sticker content is clip text,
/// drawn with drawtext like text clips), `effect`/`effectStrength`
/// (timed effect-range clips: blur/denoise/filter-preset name,
/// applied with timeline-enabled LGPL filters), `colourGrade`
/// (N4a tongcut_colour grade JSON: adjustment/HSL/curves/LUT,
/// compiled into the same render graph preview uses; a missing
/// LUT file or unreadable grade refuses the export honestly),
/// `beauty`
/// (BeautySettings JSON; saved per clip, NOT applied in export
/// until a landmark model is bundled — warned, not dropped).
///
/// All emitted filters are LGPL-clean (J1): colour compiles to
/// colorbalance/curves/hue, blur to gblur, denoise to nlmeans —
/// never the GPL eq/boxblur/hqdn3d absent from the pinned build.
class ExportPlan {
  const ExportPlan({
    required this.args,
    required this.duration,
    required this.warnings,
    required this.graphHashes,
    this.compositedClipIds = const [],
  });

  /// FFmpeg arguments (excluding the binary name), ending with the
  /// temp output path. Promotion to the final path is the caller's
  /// job, only after success (no partial file in the gallery).
  final List<String> args;

  /// Timeline duration being exported (for progress reporting).
  final Duration duration;

  /// Things the user should know before exporting.
  final List<String> warnings;

  /// Render-graph hash per base video clip, in timeline order. The
  /// preview descriptor for a clip carries the same hash.
  final List<String> graphHashes;

  /// Overlay/text/caption/sticker/audio clip ids composited into
  /// the export (J1), in paint/mix order. Base clips are in
  /// [graphHashes] instead.
  final List<String> compositedClipIds;
}

/// One layer active at a timeline instant, for preview parity (J1):
/// the preview stage lists exactly the layers export composites at
/// the playhead, in the same order.
class CompositeLayer {
  const CompositeLayer({
    required this.trackType,
    required this.clipId,
    required this.label,
    required this.kind,
  });

  final core.TrackType trackType;
  final String clipId;
  final String label;

  /// `base`, `overlay`, `text`, `sticker`, `effect` or `audio`.
  final String kind;

  @override
  String toString() => '$kind:${label.isEmpty ? clipId : label}';
}

bool _anySolo(core.Project project) =>
    project.timeline.tracks.any((t) => t.solo && t.clips.isNotEmpty);

/// Layers export composites at [time], in paint/mix order (base
/// first, then overlay/text in track order, audio last). Hidden,
/// muted and solo-excluded layers are omitted — the same rules
/// [planExport] applies, so preview and export agree.
List<CompositeLayer> previewLayersAt(core.Project project, Duration time) {
  final layers = <CompositeLayer>[];
  final solo = _anySolo(project);
  core.Track? base;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video) {
      base = track;
      break;
    }
  }
  final baseClip = base?.clipAt(time);
  if (base != null && baseClip != null && !base.hidden) {
    layers.add(
      CompositeLayer(
        trackType: base.type,
        clipId: baseClip.id,
        label: baseClip.label,
        kind: 'base',
      ),
    );
  }
  for (final track in project.timeline.tracks) {
    if (track.id == base?.id || track.hidden) continue;
    final clip = track.clipAt(time);
    if (clip == null) continue;
    switch (track.type) {
      case core.TrackType.video:
      case core.TrackType.overlay:
        layers.add(
          CompositeLayer(
            trackType: track.type,
            clipId: clip.id,
            label: clip.label,
            kind: 'overlay',
          ),
        );
      case core.TrackType.text:
      case core.TrackType.caption:
        layers.add(
          CompositeLayer(
            trackType: track.type,
            clipId: clip.id,
            label: clip.text ?? clip.label,
            kind: track.type == core.TrackType.caption ? 'caption' : 'text',
          ),
        );
      case core.TrackType.sticker:
        if (clip.mediaId != null) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.label,
              kind: 'overlay',
            ),
          );
        } else if ((clip.text ?? '').trim().isNotEmpty) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.text!.trim(),
              kind: 'sticker',
            ),
          );
        }
      case core.TrackType.audio:
        if (!track.muted && !(solo && !track.solo)) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.label,
              kind: 'audio',
            ),
          );
        }
      case core.TrackType.effect:
        layers.add(
          CompositeLayer(
            trackType: track.type,
            clipId: clip.id,
            label: clip.label,
            kind: 'effect',
          ),
        );
    }
  }
  return layers;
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
  // N4a: full colour grade in the shared preview/export graph.
  final ColourGradeNode grade;
  try {
    grade = colourGradeForClip(clip);
  } on FormatException catch (e) {
    throw StateError(
      'Colour grade on clip "${clip.label}" is unreadable ($e). '
      'Reset it in Filters > Adjust before exporting.',
    );
  }
  if (!grade.isIdentity) nodes.add(grade);
  final blur = clip.properties['blurSigma'];
  if (blur is num && blur > 0) {
    nodes.add(BlurNode(sigma: blur.toDouble()));
  }
  final denoise = clip.properties['denoise'];
  if (denoise is num && denoise > 0) {
    nodes.add(DenoiseNode(strength: denoise.toDouble()));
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

String _seconds(Duration d) => formatFilterNumber(d.inMicroseconds / 1e6);

double _propNum(core.Clip clip, String key, double fallback) {
  final value = clip.properties[key];
  return value is num ? value.toDouble() : fallback;
}

/// Plans an export of [project] at [preset] to [tempOutputPath].
///
/// [bin] is the probed media bin keyed by media id. Throws
/// [StateError] with a user-readable message when there is nothing
/// exportable (no video/overlay/text clips, missing media).
ExportPlan planExport({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required ExportPreset preset,
  required String tempOutputPath,

  /// Probed encoder name for the preset's codec (see
  /// MediaGatewayExportEncoder.pickVideoEncoder). Defaults to the
  /// preset's LGPL software encoder; callers on a distro system
  /// FFmpeg without libopenh264/libkvazaar pass the probed name
  /// (libx264/libx265 there only — the bundled build never contains
  /// them) instead of failing the export (J1/N5a).
  String? videoEncoder,

  /// Installed bundled-font paths by pack id (K2, see
  /// [installBundledFonts]). Text clips without an explicit
  /// `fontFile` property resolve through the pack — by `fontId`
  /// property, else by detected script (Gurmukhi/Devanagari/Latin)
  /// and `fontBold` — so drawtext always gets a real `fontfile=`
  /// on Android, whose FFmpeg build has no fontconfig/system fonts.
  Map<String, String> bundledFontPaths = const {},
}) {
  // N5a: every preset container is planned, not just MP4/MOV.
  // Audio-only presets have no output frame; the graph still
  // composites at canvas size (so an audio-only timeline with no
  // video track plans over black+silence) and only the audio
  // stream is mapped out.
  final audioOnly = preset.isAudioOnly;
  final width = preset.width ?? project.canvas.width;
  final height = preset.height ?? project.canvas.height;
  core.Track? videoTrack;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video) {
      videoTrack = track;
      break;
    }
  }
  final baseClips = (videoTrack == null || videoTrack.hidden)
      ? const <core.Clip>[]
      : videoTrack.clips;
  final solo = _anySolo(project);
  final warnings = <String>[];

  bool audioAudible(core.Track track) =>
      !track.hidden && !track.muted && !(solo && !track.solo);

  // Total duration: base plus every composited layer, so an
  // overlay/text/music tail past the base video is exported over
  // black+silence instead of being cut off.
  var total = Duration.zero;
  void extendTotal(Duration end) {
    if (end > total) total = end;
  }

  for (final clip in baseClips) {
    extendTotal(clip.end);
  }
  for (final track in project.timeline.tracks) {
    if (track.id == videoTrack?.id || track.hidden) continue;
    for (final clip in track.clips) {
      switch (track.type) {
        case core.TrackType.video:
        case core.TrackType.overlay:
        case core.TrackType.text:
        case core.TrackType.caption:
          extendTotal(clip.end);
        case core.TrackType.sticker:
          if (clip.mediaId != null || (clip.text ?? '').trim().isNotEmpty) {
            extendTotal(clip.end);
          }
        case core.TrackType.audio:
          if (audioAudible(track)) extendTotal(clip.end);
        case core.TrackType.effect:
          break;
      }
    }
  }
  if (total == Duration.zero) {
    throw StateError(
      'Nothing to export yet — import a clip onto the video track first.',
    );
  }
  // K3: beauty settings are saved per clip but cannot be applied
  // in export until a face-landmark model is approved and bundled
  // (docs/BEAUTY_MODEL_LICENCES.md). Warn per clip, never drop
  // silently.
  for (final clip in baseClips) {
    final raw = clip.properties['beauty'];
    if (raw is Map) {
      var active = true;
      try {
        active = !beauty.BeautySettings.fromJson(
          raw.map((k, v) => MapEntry(k.toString(), v)),
        ).isIdentity;
      } on Object {
        active = true; // unreadable beauty data: still warn
      }
      if (active) {
        warnings.add(
          'Beauty settings on clip "${clip.label}" are saved but '
          'not applied in export yet (no landmark model bundled).',
        );
      }
    }
  }
  // N4a: a grade LUT whose installed file vanished must refuse
  // the export, not encode ungraded or fail inside FFmpeg.
  for (final track in project.timeline.tracks) {
    if (track.hidden) continue;
    for (final clip in track.clips) {
      final ColourGradeNode grade;
      try {
        grade = colourGradeForClip(clip);
      } on FormatException catch (e) {
        throw StateError(
          'Colour grade on clip "${clip.label}" is unreadable ($e). '
          'Reset it in Filters > Adjust before exporting.',
        );
      }
      if (grade.hasLut && !File(grade.lutPath!).existsSync()) {
        throw StateError(
          'LUT "${grade.lutName ?? grade.lutPath}" on clip '
          '"${clip.label}" is missing (${grade.lutPath}). '
          'Re-import it in Filters > LUT before exporting.',
        );
      }
    }
  }
  if (videoTrack != null && videoTrack.hidden && videoTrack.clips.isNotEmpty) {
    warnings.add('Video track is hidden; export base is black canvas.');
  }
  if (audioOnly) {
    warnings.add(
      'Audio-only ${preset.container.extension.toUpperCase()} export: '
      'video, text and sticker layers are not included.',
    );
  }
  if (preset.container == ExportContainer.gif) {
    warnings.add('GIF export has no audio track.');
  }
  final baseMuted =
      videoTrack != null && (videoTrack.muted || (solo && !videoTrack.solo));
  if (videoTrack != null && videoTrack.muted) {
    warnings.add('Video track is muted; its audio is silent in export.');
  } else if (videoTrack != null && solo && !videoTrack.solo) {
    warnings.add('Solo is active; base video audio is excluded from the mix.');
  }

  final inputArgs = <String>[];
  var inputCount = 0;
  int addInput(media.ProbedMediaAsset asset, core.Clip clip) {
    if (asset.kind == media.MediaKind.image) {
      inputArgs.addAll([
        '-loop',
        '1',
        '-t',
        _seconds(clip.duration),
        '-i',
        asset.uri,
      ]);
    } else {
      inputArgs.addAll(['-i', asset.uri]);
    }
    return inputCount++;
  }

  media.ProbedMediaAsset assetFor(core.Clip clip) {
    final asset = clip.mediaId == null ? null : bin[clip.mediaId];
    if (asset == null) {
      throw StateError(
        'Clip "${clip.label}" references media that is not in the '
        'media bin (broken link). Re-import it before exporting.',
      );
    }
    return asset;
  }

  // --- Base video track: concat of per-clip render graphs. --------
  final chains = <String>[];
  final graphHashes = <String>[];
  var segment = 0;
  var cursor = Duration.zero;

  void addGap(Duration gap) {
    if (gap <= Duration.zero) return;
    chains.add(
      'color=c=black:s=${width}x$height:r=${project.fps}'
      ':d=${_seconds(gap)},setsar=1,format=yuv420p,fps=${project.fps}'
      '[v$segment]',
    );
    chains.add(
      'anullsrc=channel_layout=stereo:sample_rate=48000'
      ',atrim=0:${_seconds(gap)},asetpts=PTS-STARTPTS[a$segment]',
    );
    segment++;
  }

  for (final clip in baseClips) {
    if (clip.start > cursor) addGap(clip.start - cursor);
    final asset = assetFor(clip);
    final realInputIndex = addInput(asset, clip);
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
    if (baseMuted && compiled.audioLabel != null) {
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
      // L1 audio tool: per-clip fades on base-clip audio too (the
      // mix chain already fades audio/overlay clips the same way).
      final fadeInMs = _propNum(clip, 'fadeInMs', 0);
      final fadeOutMs = _propNum(clip, 'fadeOutMs', 0);
      final fades = StringBuffer();
      if (fadeInMs > 0) {
        fades.write(
          ',afade=t=in:st=0:d=${formatFilterNumber(fadeInMs / 1000)}',
        );
      }
      if (fadeOutMs > 0) {
        final start = clip.duration.inMicroseconds / 1e6 - fadeOutMs / 1000;
        fades.write(
          ',afade=t=out:st=${formatFilterNumber(math.max(0, start))}'
          ':d=${formatFilterNumber(fadeOutMs / 1000)}',
        );
      }
      filter = filter.replaceAll(
        '[aout]',
        '$speedAudio$fades,aresample=48000[a$segment]',
      );
    } else {
      chains.add(
        'anullsrc=channel_layout=stereo:sample_rate=48000'
        ',atrim=0:${_seconds(clip.duration)},asetpts=PTS-STARTPTS'
        '[a$segment]',
      );
    }
    chains.add(filter);
    segment++;
    cursor = clip.end;
  }
  if (cursor < total) addGap(total - cursor);
  final concatInputs = [for (var i = 0; i < segment; i++) '[v$i][a$i]'].join();
  chains.add('${concatInputs}concat=n=$segment:v=1:a=1[vbase][abase]');

  // --- Overlay / text / audio layers in track paint order. --------
  final compositedClipIds = <String>[];
  final mixLabels = <String>[];
  var videoLabel = 'vbase';
  var layer = 0;

  String audioChainFor(
    core.Clip clip,
    media.ProbedMediaAsset asset,
    int inputIndex,
  ) {
    final label = 'am${mixLabels.length}';
    final filters = <String>[
      'atrim=start=${_seconds(clip.sourceIn)}'
          ':end=${_seconds(clip.sourceIn + (clip.freezeFrame ? clip.duration : clip.sourceDuration))}',
      'asetpts=PTS-STARTPTS',
      if (clip.speed != 1.0 && !clip.freezeFrame) _atempoChain(clip.speed),
    ];
    final volume = clip.baseValues[core.KeyframeProperty.volume] ?? 1.0;
    if (volume != 1.0) filters.add('volume=${formatFilterNumber(volume)}');
    final fadeInMs = _propNum(clip, 'fadeInMs', 0);
    final fadeOutMs = _propNum(clip, 'fadeOutMs', 0);
    if (fadeInMs > 0) {
      filters.add('afade=t=in:st=0:d=${formatFilterNumber(fadeInMs / 1000)}');
    }
    if (fadeOutMs > 0) {
      final start = clip.duration.inMicroseconds / 1e6 - fadeOutMs / 1000;
      filters.add(
        'afade=t=out:st=${formatFilterNumber(math.max(0, start))}'
        ':d=${formatFilterNumber(fadeOutMs / 1000)}',
      );
    }
    filters.add('aresample=48000');
    filters.add('aformat=channel_layouts=stereo');
    final delayMs = clip.start.inMilliseconds;
    if (delayMs > 0) filters.add('adelay=$delayMs|$delayMs');
    filters.add('apad');
    filters.add('atrim=0:${_seconds(total)}');
    chains.add('[$inputIndex:a]${filters.join(',')}[$label]');
    mixLabels.add(label);
    return label;
  }

  void compositeOverlay(core.Track track, core.Clip clip) {
    final asset = assetFor(clip);
    final inputIndex = addInput(asset, clip);
    final sourceW = asset.probe.displayWidth ?? width;
    final sourceH = asset.probe.displayHeight ?? height;
    final scale = clip.baseValues[core.KeyframeProperty.scale] ?? 1.0;
    final fit = math.min(width / sourceW, height / sourceH) * scale;
    int even(double v) => math.max(2, (v / 2).round() * 2);
    final filters = <String>[
      'trim=start=${_seconds(clip.sourceIn)}'
          ':end=${_seconds(clip.sourceIn + (clip.freezeFrame ? clip.duration : clip.sourceDuration))}',
      clip.freezeFrame || clip.speed == 1.0
          ? 'setpts=PTS-STARTPTS+${_seconds(clip.start)}/TB'
          : 'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}'
                '+${_seconds(clip.start)}/TB',
      'fps=${project.fps}',
    ];
    final filterName = clip.properties['filter'];
    if (filterName is String && filterName.isNotEmpty) {
      filters.addAll(
        colourFiltersForParams(FilterPreset.byName(filterName).params),
      );
    }
    // N4a: overlay clips carry the same grade; linear part joins
    // this chain, a partial-intensity LUT splits it (below).
    final grade = colourGradeForClip(clip);
    if (!grade.isIdentity) filters.addAll(grade.toFfmpegFilters());
    final blur = _propNum(clip, 'blurSigma', 0);
    if (blur > 0) filters.add('gblur=sigma=${formatFilterNumber(blur)}');
    final denoise = _propNum(clip, 'denoise', 0);
    if (denoise > 0) {
      filters.add('nlmeans=s=${formatFilterNumber(denoise.clamp(1, 30))}');
    }
    filters.add(
      'scale=${even(sourceW * fit)}:${even(sourceH * fit)}'
      ':flags=lanczos',
    );
    filters.add('format=rgba');
    final rotation = clip.baseValues[core.KeyframeProperty.rotation] ?? 0.0;
    if (rotation != 0) {
      final radians = formatFilterNumber(rotation * math.pi / 180);
      filters.add(
        'rotate=$radians'
        ':ow=ceil(rotw($radians)/2)*2'
        ':oh=ceil(roth($radians)/2)*2:c=none',
      );
    }
    final opacity = clip.baseValues[core.KeyframeProperty.opacity] ?? 1.0;
    if (opacity != 1.0) {
      filters.add('colorchannelmixer=aa=${formatFilterNumber(opacity)}');
    }
    filters.add('setsar=1');
    final ovLabel = 'ov$layer';
    final lutFragment = grade.lutGraphFragment(
      inputLabel: 'ovgrade$layer',
      outputLabel: ovLabel,
      scratchPrefix: 'ovgrade${layer}lut',
    );
    if (lutFragment == null) {
      chains.add('[$inputIndex:v]${filters.join(',')}[$ovLabel]');
    } else {
      // Grade filters already ran in the linear chain; the LUT
      // blend is the last grade step, before scale/rotate in
      // spirit — geometry filters are already in the chain, so
      // the blend applies to the composited-size overlay frame.
      chains.add('[$inputIndex:v]${filters.join(',')}[ovgrade$layer]');
      chains.add(lutFragment);
    }
    final posX = clip.baseValues[core.KeyframeProperty.positionX] ?? 0.0;
    final posY = clip.baseValues[core.KeyframeProperty.positionY] ?? 0.0;
    final outLabel = 'vc${layer++}';
    chains.add(
      '[$videoLabel][$ovLabel]'
      'overlay=x=(main_w-overlay_w)/2+${formatFilterNumber(posX * width)}'
      ':y=(main_h-overlay_h)/2+${formatFilterNumber(posY * height)}'
      ":enable='between(t,${_seconds(clip.start)},${_seconds(clip.end)})'"
      ':eof_action=pass[$outLabel]',
    );
    videoLabel = outLabel;
    compositedClipIds.add(clip.id);
    // Overlay clip audio joins the mix unless muted/solo-excluded.
    if (asset.probe.hasAudio && audioAudible(track)) {
      audioChainFor(clip, asset, inputIndex);
    }
  }

  void compositeText(core.Track track, core.Clip clip) {
    final text = (clip.text ?? clip.label).trim();
    if (text.isEmpty) {
      warnings.add('Text clip "${clip.id}" is empty; skipped in export.');
      return;
    }
    final fontSize = math.max(
      1,
      (_propNum(clip, 'fontSizeFraction', 0.05) * height).round(),
    );
    final x = (_propNum(clip, 'textX', 0.05) * width).round();
    var y = (_propNum(clip, 'textY', 0.85) * height).round();
    final argb = _propNum(clip, 'textColorArgb', 0xFFFFFFFF).toInt();
    final color =
        '0x${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'
        '@${formatFilterNumber(((argb >> 24) & 0xFF) / 255)}';
    final fontFileProp = clip.properties['fontFile'];
    String? fontFile = (fontFileProp is String && fontFileProp.isNotEmpty)
        ? fontFileProp
        : null;
    if (fontFile == null && bundledFontPaths.isNotEmpty) {
      final fontIdProp = clip.properties['fontId'];
      var font = fontForText(
        text,
        fontId: fontIdProp is String ? fontIdProp : null,
        bold: clip.properties['fontBold'] == true,
      );
      // drawtext gets one fontfile with no fallback chain: Indic
      // text under a Latin preset font would burn in as tofu, so
      // the detected script wins over the stored fontId (N4c).
      final script = detectTextScript(text);
      if ((script == 'gurmukhi' || script == 'devanagari') &&
          font.script != script) {
        font = fontForText(text, bold: clip.properties['fontBold'] == true);
      }
      fontFile = bundledFontPaths[font.id];
    }
    if (fontFile == null || fontFile.isEmpty) {
      warnings.add(
        'Text clip "${clip.label}" has no bundled font; '
        'export uses the system default font, which varies by host.',
      );
    }
    // N4c caption style (tongcut_text presets, stored on the clip
    // by caption_io): alignment/position anchor expressions, box
    // colour, stroke (drawtext border) and shadow. Clips without
    // these properties (plain text/stickers, legacy captions) keep
    // the exact legacy x/y/box rendering above.
    String argbColor(String key, int fallback) {
      final value = _propNum(clip, key, fallback.toDouble()).toInt();
      return '0x${(value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'
          '@${formatFilterNumber(((value >> 24) & 0xFF) / 255)}';
    }

    final align = clip.properties['captionAlign'];
    final position = clip.properties['captionPosition'];
    final marginX = (_propNum(clip, 'captionMarginXFraction', 0.03) * width)
        .round();
    final marginY = (_propNum(clip, 'captionMarginYFraction', 0.05) * height)
        .round();
    final lineSpacing =
        (_propNum(clip, 'captionLineSpacingFraction', 0) * height).round();
    final lineHeight = (fontSize * 1.2).round() + lineSpacing;
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) {
        y += fontSize;
        continue;
      }
      final xExpr = switch (align) {
        'center' || 'justify' => '(w-text_w)/2',
        'right' => 'w-text_w-$marginX',
        'left' => '$marginX',
        _ => '$x',
      };
      final yExpr = switch (position) {
        'top' => '${marginY + i * lineHeight}',
        'center' =>
          '(h-text_h)/2+${((i - (lines.length - 1) / 2) * lineHeight).round()}',
        'bottom' => 'h-text_h-$marginY-${(lines.length - 1 - i) * lineHeight}',
        _ => '$y',
      };
      final buffer = StringBuffer('drawtext=');
      if (fontFile != null && fontFile.isNotEmpty) {
        buffer.write("fontfile='${escapeFilterQuoted(fontFile)}':");
      }
      buffer
        ..write("text='${escapeFilterQuoted(line)}'")
        ..write(':expansion=none')
        ..write(':fontsize=$fontSize')
        ..write(':fontcolor=$color')
        ..write(':x=$xExpr:y=$yExpr');
      if (clip.properties['textBox'] == true) {
        final boxColor = clip.properties.containsKey('textBoxColorArgb')
            ? argbColor('textBoxColorArgb', 0x80000000)
            : 'black@0.5';
        buffer.write(':box=1:boxcolor=$boxColor:boxborderw=8');
      }
      final strokeWidth =
          (_propNum(clip, 'captionStrokeWidthFraction', 0) * height).round();
      if (strokeWidth > 0) {
        buffer.write(
          ':borderw=$strokeWidth'
          ':bordercolor=${argbColor('captionStrokeColorArgb', 0xFF000000)}',
        );
      }
      final shadowX = (_propNum(clip, 'captionShadowXFraction', 0) * height)
          .round();
      final shadowY = (_propNum(clip, 'captionShadowYFraction', 0) * height)
          .round();
      if (shadowX != 0 || shadowY != 0) {
        buffer.write(
          ':shadowx=$shadowX:shadowy=$shadowY'
          ':shadowcolor=${argbColor('captionShadowColorArgb', 0x99000000)}',
        );
      }
      buffer.write(
        ":enable='between(t,${_seconds(clip.start)},${_seconds(clip.end)})'",
      );
      final outLabel = 'vc${layer++}';
      chains.add('[$videoLabel]$buffer[$outLabel]');
      videoLabel = outLabel;
      y += lineHeight;
    }
    compositedClipIds.add(clip.id);
  }

  void compositeEffect(core.Track track, core.Clip clip) {
    final effect = clip.properties['effect'];
    final strength = _propNum(clip, 'effectStrength', 6);
    final List<String> filters;
    if (effect == 'blur') {
      filters = ['gblur=sigma=${formatFilterNumber(strength.clamp(0.1, 50))}'];
    } else if (effect == 'denoise') {
      filters = ['nlmeans=s=${formatFilterNumber(strength.clamp(1, 30))}'];
    } else if (effect is String &&
        FilterPreset.values.any((preset) => preset.name == effect)) {
      filters = colourFiltersForParams(FilterPreset.byName(effect).params);
    } else {
      warnings.add(
        'Effect clip "${clip.label}" has unknown effect '
        '"$effect"; not composited into export.',
      );
      return;
    }
    if (filters.isEmpty) {
      warnings.add(
        'Effect clip "${clip.label}" resolves to no filters; '
        'not composited into export.',
      );
      return;
    }
    final enable =
        ":enable='between(t,${_seconds(clip.start)},${_seconds(clip.end)})'";
    final outLabel = 'vc${layer++}';
    chains.add(
      '[$videoLabel]${filters.map((f) => '$f$enable').join(',')}[$outLabel]',
    );
    videoLabel = outLabel;
    compositedClipIds.add(clip.id);
  }

  for (final track in project.timeline.tracks) {
    if (track.id == videoTrack?.id || track.clips.isEmpty) continue;
    final name = track.name.isEmpty ? track.type.name : track.name;
    if (track.hidden) {
      warnings.add(
        '$name track (${track.clips.length} clip(s)) is hidden; '
        'not composited into export.',
      );
      continue;
    }
    switch (track.type) {
      case core.TrackType.video:
      case core.TrackType.overlay:
        for (final clip in track.clips) {
          compositeOverlay(track, clip);
        }
      case core.TrackType.text:
      case core.TrackType.caption:
        for (final clip in track.clips) {
          compositeText(track, clip);
        }
      case core.TrackType.sticker:
        for (final clip in track.clips) {
          if (clip.mediaId != null) {
            compositeOverlay(track, clip);
          } else if ((clip.text ?? '').trim().isNotEmpty) {
            // Own word/symbol sticker: drawn with drawtext and the
            // bundled OFL font named by fontId, like a text clip.
            compositeText(track, clip);
          } else {
            warnings.add(
              'Sticker clip "${clip.label}" has no media or '
              'content; not composited into export.',
            );
          }
        }
      case core.TrackType.audio:
        if (!audioAudible(track)) {
          warnings.add(
            '$name track is ${track.muted ? 'muted' : 'solo-excluded'}; '
            'its audio is not in the export mix.',
          );
          break;
        }
        for (final clip in track.clips) {
          final asset = assetFor(clip);
          if (!asset.probe.hasAudio) {
            warnings.add(
              'Audio clip "${clip.label}" has no audio '
              'stream; skipped in export mix.',
            );
            continue;
          }
          final inputIndex = addInput(asset, clip);
          audioChainFor(clip, asset, inputIndex);
          compositedClipIds.add(clip.id);
        }
      case core.TrackType.effect:
        for (final clip in track.clips) {
          compositeEffect(track, clip);
        }
    }
  }

  // Convert to the preset frame rate here (base/overlay chains run
  // at project fps): the exported file's fps is the preset's.
  if (audioOnly) {
    // Sink the composited video: an unconnected filtergraph output
    // is an FFmpeg error, and audio-only maps no video stream.
    chains.add('[$videoLabel]fps=${preset.fps},nullsink');
  } else if (preset.container == ExportContainer.gif) {
    // Two-pass palette in one graph: far better colour than the
    // single-pass GIF encoder's fixed palette.
    chains.add('[$videoLabel]fps=${preset.fps},split[gifsrc][gifpalin]');
    chains.add('[gifpalin]palettegen=stats_mode=diff[gifpal]');
    chains.add('[gifsrc][gifpal]paletteuse=dither=bayer[vfinal]');
  } else {
    chains.add('[$videoLabel]fps=${preset.fps}[vfinal]');
  }
  // GIF maps no audio stream: sink the mix instead of labelling it.
  final audioSink = preset.container == ExportContainer.gif
      ? ',anullsink'
      : '[afinal]';
  if (mixLabels.isEmpty) {
    chains.add('[abase]anull$audioSink');
  } else {
    final inputs = ['[abase]', for (final l in mixLabels) '[$l]'].join();
    chains.add(
      '${inputs}amix=inputs=${mixLabels.length + 1}'
      ':duration=first:dropout_transition=0:normalize=0$audioSink',
    );
  }

  // Encoding tail from tongcut_export (one source for codec/
  // container rules: AAC vs Opus, hvc1, GIF, MP3/WAV, GPL refusal).
  // The graph already sized the frame, so no fit-to-frame -vf;
  // temp path ends in .part, so name the muxer explicitly.
  final encoder = videoEncoder ?? preset.videoCodec.softwareEncoder;
  final args = <String>[
    '-y',
    ...inputArgs,
    '-filter_complex',
    chains.join(';'),
    if (!audioOnly) ...['-map', '[vfinal]'],
    if (preset.container != ExportContainer.gif) ...['-map', '[afinal]'],
    ...const FfmpegArgsBuilder().encodingArgs(
      preset: preset,
      outputPath: tempOutputPath,
      videoEncoder: audioOnly || preset.container == ExportContainer.gif
          ? null
          : encoder,
      fitToFrame: false,
      muxerFormat: preset.container.extension,
      // Only a probed distro-system encoder can be GPL here; the
      // bundled LGPL build never contains libx264/libx265.
      allowSystemGplEncoder: encoder == 'libx264' || encoder == 'libx265',
    ),
  ];

  return ExportPlan(
    args: args,
    duration: total,
    warnings: warnings,
    graphHashes: graphHashes,
    compositedClipIds: compositedClipIds,
  );
}

/// Export preset matching the project canvas shape at [tier], in
/// the chosen [container]/[videoCodec] (N5a export dialog). The
/// preset model refuses invalid combinations (VP9-in-MP4, GIF with
/// a non-H.264 nominal codec, audio container with a video codec);
/// audio-only containers ignore tier/fps dimensions.
ExportPreset presetForCanvas(
  core.CanvasSettings canvas, {
  ResolutionTier tier = ResolutionTier.p720,
  int fps = 30,
  VideoCodec videoCodec = VideoCodec.h264,
  ExportContainer container = ExportContainer.mp4,
  int audioBitrateKbps = 192,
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
  final audioOnly = container.isAudioOnly;
  return ExportPreset(
    id: 'canvas-${tier.label}-${container.extension}-${videoCodec.name}',
    label: audioOnly
        ? 'Audio only ${container.extension.toUpperCase()}'
        : '${tier.label} ${width}x$height ${fps.clamp(kMinFps, kMaxFps)}fps '
              '${videoCodec.label} ${container.extension.toUpperCase()}',
    tier: tier,
    size: size,
    fps: fps.clamp(kMinFps, kMaxFps),
    videoCodec: audioOnly ? VideoCodec.none : videoCodec,
    container: container,
    audioBitrateKbps: audioBitrateKbps,
    widthOverride: audioOnly ? null : width,
    heightOverride: audioOnly ? null : height,
  );
}
