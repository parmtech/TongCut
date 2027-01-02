import 'dart:io';
import 'dart:math' as math;

import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';
import 'package:tongcut_text/tongcut_text.dart' as textanim;
import 'package:tongcut_track/tongcut_track.dart' as track;

import 'adjustment_layer.dart';
import 'audio_depth2.dart';
import 'audio_fx.dart';
import 'colour_grade.dart';
import 'effect_library.dart';
import 'effect_plugin.dart';
import 'media_depth.dart';
import 'layer_animation.dart';
import 'font_pack.dart';
import 'motion_edit.dart';
import 'motion_tracking.dart';
import 'text_animation.dart';
import 'template_slots.dart';
import 'text_decoration.dart';
import 'track_effects.dart';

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
/// `textStroke*`/`textShadow*`/`textGlow*`/`textBackground*`
/// (per-property decoration, see text_decoration.dart; legacy
/// `captionStroke*`/`captionShadow*`/`textBox*` read as the same),
/// `textAnimation`/`lyrics` (own in/out/loop presets + lyrics
/// highlight from manual captions, same formulas preview
/// evaluates; unreadable data refuses export), `stickerId` (own catalogue id; the sticker content is clip text,
/// drawn with drawtext like text clips), `stickerShapeId` (own SVG
/// shape id; the caller rasterises the bundled artwork in-app to a
/// transparent PNG passed via `stickerPngPaths`, composited here
/// with `overlay` at `textX`/`textY`/`stickerSizeFraction`),
/// `stickerAnimId` (own animated sticker; caller rasterises one
/// transparent PNG per export frame from the same frame-at-time
/// math the preview paints, passed via `animatedStickerSequences`
/// as an image2 pattern and composited with `overlay` — a missing
/// sequence refuses the export, never a silent static fallback),
/// `stickerAnimLoop` (`loop`/`pingPong`/`once`), `effect`/`effectStrength`
/// (timed effect-range clips: blur/denoise/filter-preset name,
/// applied with timeline-enabled LGPL filters), `colourGrade`
/// (N4a tongcut_colour grade JSON: adjustment/HSL/curves/wheels/
/// LUT, compiled into the same render graph preview uses; a
/// missing LUT file or unreadable grade refuses the export
/// honestly), `adjustmentLayer` (timed grade over every track
/// below it in track order, split/blend at true opacity gated
/// to the clip range; see adjustment_layer.dart),
/// `beauty`
/// (BeautySettings JSON; applied in export via the slice-18
/// on-device pre-render — clips in `beautyPrerenderedClipIds`
/// already point at beautified intermediates; any other active
/// beauty clip warns saved-not-applied, never dropped silently),
/// `eqLowDb`/`eqMidDb`/`eqHighDb`, `noiseReduction`, `voiceFx`,
/// `duckAmountDb`, `audioRole`, `fadeCurve` (N4e audio depth, see
/// audio_fx.dart — the same compiler the preview mix uses, so
/// EQ/noise/voice/ducking/fade-curve match preview exactly;
/// ducking sidechains duck-marked clips under the non-ducking
/// bus, base-track ducking applies to the whole base bus),
/// `motionSpeedCurve` (N4b tongcut_motion speed curve + source
/// span; video retimes through the curve and audio follows in
/// pitch-preserved segments at each slice's exact average speed,
/// so sync is exact at slice boundaries; reversed clips reverse
/// in bounded chunks first, then retime in playback order, so
/// variable curves combine with reverse). Effect-parameter
/// keyframes (blur/denoise/brightness/contrast/saturation/
/// effectOpacity core tracks) ride an EffectKeyframesNode in the
/// shared graph for base clips and the identical fragment on
/// overlays; on effect-range/adjustment clips effectOpacity
/// fades the range effect/layer. Keyframes ride core
/// keyframeTracks/baseValues into a MotionTransformNode in the
/// shared graph; timeline transitions with motion params join
/// base clips with xfade/acrossfade and shrink total duration,
/// with layer timings shifted to export time, `mask`/`chromaKey`/
/// `blend`/`pip`/`stabilize`/`opticalFlow` (N4d, see
/// track_effects.dart: geq alpha masks, chromakey+despill, blend
/// modes over a padded canvas frame, PiP placement, deshake
/// stabilization, minterpolate slow motion — all core libavfilter,
/// LGPL; unreadable effect data or an HSL blend mode refuses the
/// export honestly, blend/PiP stored on a base clip warns),
/// `motionAttach` (classic-CV point/object track + layer attach,
/// see motion_tracking.dart: stored samples compile to
/// piecewise-linear overlay/drawtext x/y, scale and rotation
/// expressions; unreadable attach data refuses export).
///
/// Canvas depth: the project canvas transform (crop/flip/rotate/
/// zoom/pan), background (colour / blurred fill / image) and frame
/// border ride the shared render graph (see renderCanvasFor), so
/// preview and export compile the identical canvas stage. An image
/// background is one extra looped input split per base segment
/// into the compiler's [canvasbg] pads; a missing image file
/// refuses the export. The frame drawbox is applied again after
/// overlay/text compositing so it borders the finished picture.
///
/// All emitted filters are LGPL-clean (J1): colour compiles to
/// colorbalance/curves/hue, blur to gblur, denoise to nlmeans —
/// never the GPL eq/boxblur/hqdn3d absent from the pinned build.
/// Caller-rasterised transparent PNG frame sequence for one
/// animated-sticker clip (see animated_sticker.dart): [patternPath]
/// is an FFmpeg image2 pattern (`.../frame-%04d.png`), frame i
/// sampled at i/[fps] clip-local seconds, [frameCount] frames.
class AnimatedStickerSequenceInput {
  const AnimatedStickerSequenceInput({
    required this.patternPath,
    required this.fps,
    required this.frameCount,
  });

  final String patternPath;
  final int fps;
  final int frameCount;
}

/// How text/caption/word-sticker clips burn into the export.
///
/// [drawtext] is the FFmpeg `drawtext` filter (needs libfreetype;
/// Android/desktop bundled builds have it). [prerenderedOverlay]
/// is for builds WITHOUT drawtext — the iOS bundled FFmpeg is
/// built with no external deps (native/ffmpeg/scripts/build-ios.sh
/// TC_DEPS empty), so it has no drawtext/subtitles/ass filter at
/// all and a drawtext graph fails outright there. In overlay mode
/// the planner emits one transparent PNG input per text segment
/// (see [TextOverlaySegment]) composited with `overlay`, exactly
/// like SVG shape stickers; the caller rasterises each segment
/// in-app with the bundled OFL fonts (text_overlay_raster.dart),
/// which also gives correct Indic shaping that drawtext lacks.
/// Segment timing/position/animation expressions are the same
/// formulas the drawtext path and the preview use.
enum TextBurnInMode { drawtext, prerenderedOverlay }

/// One pre-rendered text segment the caller must rasterise to
/// [path] before running the export (slice E, iOS text burn-in).
/// A segment is one logical line for one time window: typewriter
/// prefixes and lyrics lines are separate segments, matching the
/// drawtext passes they replace. Decoration (stroke/shadow/glow/
/// background) is baked into the PNG by the rasteriser; alpha/
/// scale/offset animation stays in the filter graph so it is
/// evaluated per frame exactly like drawtext expressions were.
class TextOverlaySegment {
  const TextOverlaySegment({
    required this.clipId,
    required this.index,
    required this.path,
    required this.text,
    required this.fontId,
    required this.bold,
    required this.fontSizePx,
    required this.colorArgb,
    required this.alphaMultiplier,
    required this.decoration,
    required this.canvasWidth,
    required this.canvasHeight,
    required this.start,
    required this.end,
  });

  final String clipId;
  final int index;

  /// Where the caller writes the transparent PNG (planner-chosen
  /// under the caller's text-overlay directory).
  final String path;
  final String text;

  /// Bundled OFL font pack id (font_pack.dart), already resolved
  /// for script/bold exactly as the drawtext fontfile was.
  final String fontId;
  final bool bold;
  final int fontSizePx;
  final int colorArgb;

  /// Lyrics dimming / highlight factor baked into the PNG alpha.
  final double alphaMultiplier;
  final TextDecoration decoration;
  final int canvasWidth;
  final int canvasHeight;

  /// Export-time window the segment is visible in.
  final Duration start;
  final Duration end;
}

/// Transparent padding (px) the text-overlay rasteriser leaves
/// around the glyphs for stroke/shadow/glow/background, so the
/// planner can offset the overlay by exactly this much and the
/// glyph anchor lands where drawtext would put it. One formula,
/// shared by planner and rasteriser (text_overlay_raster.dart).
int textOverlayPadPx(TextDecoration decoration, int canvasHeight) {
  var pad = 2;
  if (decoration.strokeEnabled) {
    pad = math.max(
      pad,
      (decoration.strokeWidthFraction * canvasHeight).round() + 2,
    );
  }
  if (decoration.glowEnabled) {
    pad = math.max(
      pad,
      (decoration.glowRadiusFraction * canvasHeight).round() + 2,
    );
  }
  if (decoration.shadowEnabled) {
    pad = math.max(
      pad,
      math
              .max(
                (decoration.shadowXFraction * canvasHeight).abs(),
                (decoration.shadowYFraction * canvasHeight).abs(),
              )
              .round() +
          2,
    );
  }
  if (decoration.backgroundEnabled) {
    pad = math.max(
      pad,
      (decoration.backgroundPaddingFraction == null
              ? 8
              : (decoration.backgroundPaddingFraction! * canvasHeight)
                    .round()) +
          2,
    );
  }
  return pad;
}

class ExportPlan {
  const ExportPlan({
    required this.args,
    required this.duration,
    required this.warnings,
    required this.graphHashes,
    this.compositedClipIds = const [],
    this.textOverlaySegments = const [],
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

  /// Text segments to rasterise before running [args] when the
  /// plan was made with [TextBurnInMode.prerenderedOverlay]
  /// (empty in drawtext mode). Fail closed: a segment that cannot
  /// be rasterised refuses the export, never a silent text drop.
  final List<TextOverlaySegment> textOverlaySegments;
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
    this.detail = '',
  });

  final core.TrackType trackType;
  final String clipId;
  final String label;

  /// `base`, `overlay`, `text`, `sticker`, `effect`,
  /// `adjustment` or `audio`.
  final String kind;

  /// N4d track-effect labels active on this layer (mask/chroma/
  /// blend/pip/stabilize/optical-flow), `+`-joined, empty when
  /// none. The preview stage shows these so the layers it lists
  /// carry the same effects export applies (the shader frame does
  /// not apply them yet — labelled in the Effects sheet).
  final String detail;

  @override
  String toString() =>
      '$kind${detail.isEmpty ? '' : '($detail)'}:'
      '${label.isEmpty ? clipId : label}';
}

/// Effect detail for a preview layer, fail-soft (unreadable
/// effect data shows as `effects-unreadable`, export refuses):
/// N4d track effects + layer animation + effect-library stack.
String _effectDetail(core.Clip clip) {
  try {
    final anim = layerAnimationForClip(clip);
    return [
      ...trackEffectsForClip(clip).describe(),
      if (describeEffectKeyframes(clip).isNotEmpty)
        describeEffectKeyframes(clip),
      if (motionAttachForClip(clip) != null)
        'track-${motionAttachForClip(clip)!.mode.name}',
      if (anim.isActive) 'anim:${describeLayerAnimation(anim)}',
      if (describeLibraryEffects(libraryEffectsForClip(clip)).isNotEmpty)
        describeLibraryEffects(libraryEffectsForClip(clip)),
      if (hasPluginEffects(clip))
        core.describePluginResolutions(pluginResolutionsForClip(clip)),
    ].join('+');
  } on Object {
    return 'effects-unreadable';
  }
}

/// Library effect stack on [clip], refusing the export on
/// unreadable data (never encode without an effect the
/// project asked for).
List<AppliedLibraryEffect> _libraryFor(core.Clip clip) {
  try {
    return libraryEffectsForClip(clip);
  } on FormatException catch (e) {
    throw StateError(e.message);
  }
}

/// True when [clip] carries library and/or plugin effects.
bool _hasPostEffects(core.Clip clip) =>
    libraryEffectsForClipOrEmpty(clip).isNotEmpty || hasPluginEffects(clip);

/// Combined library + plugin post-effect chains for [clip]
/// (library first, then plugin, in stored order). The single
/// fragment builder preview graph-still and export share, so
/// plugin effects are preview=export by construction.
/// Missing/incompatible plugins throw [StateError] naming the
/// plugin — export refuses, never silently drops.
List<String> _postEffectChains(
  core.Clip clip, {
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  required int width,
  required int height,
  String? enable,
  Set<String> segmentationPrerenderedClipIds = const {},
}) {
  var library = _libraryFor(clip);
  // Slice I cutouts: stripped only when this base clip was
  // segmentation pre-rendered (the intermediate already
  // carries them). Otherwise libraryEffectChains refuses
  // naming the effect — export never silently drops one,
  // and overlay/range cutouts refuse (base clip only).
  if (segmentationPrerenderedClipIds.contains(clip.id)) {
    library = [
      for (final e in library)
        if (!e.preset.segmentationPrerender) e,
    ];
  }
  final resolutions = pluginResolutionsForClip(clip);
  if (library.isEmpty && resolutions.isEmpty) {
    return ['[$inputLabel]null[$outputLabel]'];
  }
  if (library.isEmpty) {
    return pluginEffectChains(
      resolutions,
      inputLabel: inputLabel,
      outputLabel: outputLabel,
      scratchPrefix: scratchPrefix,
      enable: enable,
    );
  }
  if (resolutions.isEmpty) {
    return libraryEffectChains(
      library,
      inputLabel: inputLabel,
      outputLabel: outputLabel,
      scratchPrefix: scratchPrefix,
      width: width,
      height: height,
      enable: enable,
    );
  }
  final mid = '${scratchPrefix}mid';
  return [
    ...libraryEffectChains(
      library,
      inputLabel: inputLabel,
      outputLabel: mid,
      scratchPrefix: '${scratchPrefix}lib',
      width: width,
      height: height,
      enable: enable,
    ),
    ...pluginEffectChains(
      resolutions,
      inputLabel: mid,
      outputLabel: outputLabel,
      scratchPrefix: '${scratchPrefix}plug',
      enable: enable,
    ),
  ];
}

/// Layer animation on [clip], refusing the export on
/// unreadable data.
LayerAnimationSet _layerAnimFor(core.Clip clip) {
  try {
    return layerAnimationForClip(clip);
  } on FormatException catch (e) {
    throw StateError(e.message);
  }
}

/// FFmpeg chains mixing [inputLabel] (before) with
/// [effectedLabel] (after) by strength expression [kExpr]
/// (in geq `T` seconds): maskedmerge with a generated gray
/// mask, so an effect-range / adjustment layer can fade and
/// pulse with its layer animation. k=0 is exactly the before
/// frame, k=1 exactly the effected frame.
List<String> strengthEnvelopeChains({
  required String beforeLabel,
  required String effectedLabel,
  required String outputLabel,
  required String scratchPrefix,
  required int width,
  required int height,
  required int fps,
  required double totalSeconds,
  required String kExpr,
}) {
  final mask = '${scratchPrefix}mask';
  return [
    'color=c=white:s=${width}x$height:r=$fps'
        ':d=${formatFilterNumber(totalSeconds)},format=gray'
        ",geq=lum='255*clip($kExpr,0,1)'[$mask]",
    '[$beforeLabel]format=yuv420p[${scratchPrefix}before]',
    '[$effectedLabel]format=yuv420p[${scratchPrefix}after]',
    '[${scratchPrefix}before][${scratchPrefix}after][$mask]'
        'maskedmerge[$outputLabel]',
  ];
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
        detail: [
          if (!project.canvas.isPlain) 'canvas',
          if (_effectDetail(baseClip).isNotEmpty) _effectDetail(baseClip),
        ].join('+'),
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
            detail: _effectDetail(clip),
          ),
        );
      case core.TrackType.text:
      case core.TrackType.caption:
        final animSet = textAnimationForClipOrNone(clip);
        final lyrics = track.type == core.TrackType.caption
            ? lyricsForClipOrNull(clip)
            : null;
        layers.add(
          CompositeLayer(
            trackType: track.type,
            clipId: clip.id,
            label: clip.text ?? clip.label,
            kind: track.type == core.TrackType.caption ? 'caption' : 'text',
            detail: [
              if (animSet.isActive) describeTextAnimation(animSet),
              if (layerAnimationForClipOrNone(clip).isActive)
                'anim:${describeLayerAnimation(layerAnimationForClipOrNone(clip))}',
              if (lyrics != null && lyrics.enabled) 'lyrics highlight',
              if (textDecorationForClipOrNone(clip).isActive)
                'decoration:${textDecorationForClipOrNone(clip).describe()}',
              if (track.type == core.TrackType.caption &&
                  captionCueIsCustomized(clip))
                'cue-style',
            ].join('+'),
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
              detail: _effectDetail(clip),
            ),
          );
        } else if (clip.properties['stickerAnimId'] is String) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.label,
              kind: 'sticker',
              detail: [
                'animated:${clip.properties['stickerAnimId']}',
                if (_effectDetail(clip).isNotEmpty) _effectDetail(clip),
              ].join('+'),
            ),
          );
        } else if (clip.properties['stickerShapeId'] is String) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.label,
              kind: 'sticker',
              detail: [
                'svg-shape',
                if (_effectDetail(clip).isNotEmpty) _effectDetail(clip),
              ].join('+'),
            ),
          );
        } else if ((clip.text ?? '').trim().isNotEmpty) {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.text!.trim(),
              kind: 'sticker',
              detail: _effectDetail(clip),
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
              detail: _effectDetail(clip),
            ),
          );
        }
      case core.TrackType.effect:
        if (isAdjustmentClip(clip)) {
          final settings = adjustmentLayerForClipOrNull(clip);
          // Disabled / identity / unreadable layers composite
          // nothing in export, so preview lists nothing either
          // (unreadable still refuses at export).
          if (settings != null && !settings.isNoOp) {
            layers.add(
              CompositeLayer(
                trackType: track.type,
                clipId: clip.id,
                label: clip.label,
                kind: 'adjustment',
                detail: [
                  'opacity ${(settings.opacity * 100).round()}%'
                      '${settings.grade.wheels.isIdentity ? '' : '+wheels'}',
                  if (_effectDetail(clip).isNotEmpty) _effectDetail(clip),
                ].join('+'),
              ),
            );
          }
        } else {
          layers.add(
            CompositeLayer(
              trackType: track.type,
              clipId: clip.id,
              label: clip.label,
              kind: 'effect',
              detail: [
                if (_effectDetail(clip).isNotEmpty)
                  _effectDetail(clip)
                else
                  '${clip.properties['effect'] ?? ''}',
                if (layerAnimationForClipOrNone(clip).isActive)
                  'anim:${describeLayerAnimation(layerAnimationForClipOrNone(clip))}',
              ].join('+'),
            ),
          );
        }
    }
  }
  return layers;
}

/// Shader-preview effects at [time]: the base clip's mask/chroma
/// (export post chain) plus the effect-range clip active at the
/// playhead (export timeline-enabled filters), from the identical
/// stored state export reads. Unknown range effects resolve to
/// identity here and warn at export, as before; unreadable
/// mask/chroma data resolves to identity for preview (the layer
/// detail says `effects-unreadable`; export refuses).
ShaderPreviewEffects previewShaderEffectsAt(
  core.Project project,
  Duration time,
) {
  core.Track? base;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video) {
      base = track;
      break;
    }
  }
  final baseClip = (base == null || base.hidden) ? null : base.clipAt(time);
  final fx = trackEffectsForClipOrIdentity(baseClip);
  var rangeBlurSigma = 0.0;
  FilterPreset? rangePreset;
  var rangeDenoise = false;
  var rangeDenoiseStrength = 6.0;
  final adjustmentLayers = <AdjustmentLayerPreview>[];
  var adjustmentUnreadable = false;
  // Slice H library stacks carried by the shader: base clip
  // stack in the base shader, range stack in the whole-frame
  // pass. Uncarried stacks (temporal/oversized) resolve to
  // empty here and the controller routes to the graph still.
  final aspect = project.canvas.height > 0
      ? project.canvas.width / project.canvas.height
      : 16 / 9;
  final libraryOps = baseClip == null
      ? const <LibraryPreviewOp>[]
      : libraryPreviewOpsForStack(
              libraryEffectsForClipOrEmpty(baseClip),
              aspect: aspect,
            ) ??
            const <LibraryPreviewOp>[];
  var rangeLibraryOps = const <LibraryPreviewOp>[];
  for (final track in project.timeline.tracks) {
    if (track.type != core.TrackType.effect || track.hidden) continue;
    final clip = track.clipAt(time);
    if (clip == null) continue;
    if (isAdjustmentClip(clip)) {
      try {
        final settings = adjustmentLayerForClip(clip)!;
        if (!settings.isNoOp) {
          adjustmentLayers.add(
            AdjustmentLayerPreview(
              grade: settings.grade,
              // Effect-opacity keyframes fade the layer, exactly
              // as the export strength envelope multiplies it.
              opacity:
                  settings.opacity *
                  effectValueAt(
                    clip,
                    core.KeyframeProperty.effectOpacity,
                    time - clip.start,
                    clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
                  ),
            ),
          );
        }
      } on Object {
        adjustmentUnreadable = true;
      }
      continue;
    }
    if (rangeLibraryOps.isEmpty) {
      rangeLibraryOps =
          libraryPreviewOpsForStack(
            libraryEffectsForClipOrEmpty(clip),
            aspect: aspect,
          ) ??
          const <LibraryPreviewOp>[];
    }
    if (rangePreset != null || rangeBlurSigma > 0 || rangeDenoise) {
      continue;
    }
    final effect = clip.properties['effect'];
    final strength = _propNum(clip, 'effectStrength', 6);
    // Effect-opacity keyframes scale the range blur in preview
    // (export blends at that alpha — labelled approximation,
    // same as the animated-blur blend).
    final effectOpacity = effectValueAt(
      clip,
      core.KeyframeProperty.effectOpacity,
      time - clip.start,
      clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
    );
    if (effect == 'blur') {
      rangeBlurSigma = (strength * effectOpacity).clamp(0.0, 50).toDouble();
      if (rangeBlurSigma == 0) rangeBlurSigma = 0.0001;
    } else if (effect == 'denoise') {
      rangeDenoise = true;
      rangeDenoiseStrength = strength.clamp(1, 30).toDouble();
    } else if (effect is String &&
        FilterPreset.values.any((preset) => preset.name == effect)) {
      rangePreset = FilterPreset.byName(effect);
    }
  }
  return ShaderPreviewEffects(
    mask: fx.mask,
    chromaKey: fx.chromaKey,
    rangeBlurSigma: rangeBlurSigma,
    rangePreset: rangePreset,
    rangeDenoise: rangeDenoise,
    rangeDenoiseStrength: rangeDenoiseStrength,
    adjustmentLayers: adjustmentLayers,
    adjustmentUnreadable: adjustmentUnreadable,
    libraryOps: libraryOps,
    rangeLibraryOps: rangeLibraryOps,
  );
}

/// Post filters for the labelled FFmpeg graph-still preview: the
/// base clip's chroma (+despill) / mask, its effect-library
/// stack, and the active range effect / adjustment layers, in
/// export order, to append after the compiled base graph when
/// the shader cannot honour the graph (despill, denoise, grain,
/// canvas blur/image background, library effects, ...). Returns
/// the linear filter list, whether alpha must be composited
/// over the canvas background colour (mask/chroma reveal it, as
/// export), and split/blend fragments (labels adj<i>in/out,
/// chained in order by the caller) for adjustment layers,
/// library stacks and layer-animation strength envelopes —
/// the identical fragments export compiles, gated wide open
/// because the still is already the frame at [time] (envelope
/// strength is the evaluated constant at [time]).
({
  List<String> filters,
  bool revealBackground,
  List<String> adjustmentFragments,
})
previewGraphStillPostFilters(
  core.Project project,
  Duration time, {
  int? width,
  int? height,
}) {
  final w = width ?? project.canvas.width;
  final h = height ?? project.canvas.height;
  core.Track? base;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video) {
      base = track;
      break;
    }
  }
  final baseClip = (base == null || base.hidden) ? null : base.clipAt(time);
  final filters = <String>[];
  var reveal = false;
  if (baseClip != null) {
    final fx = trackEffectsForClipOrIdentity(baseClip);
    if (fx.chromaKey != null) {
      try {
        filters.addAll(fx.chromaKey!.toFfmpegFilters());
        reveal = true;
      } on StateError {
        // Despill unresolvable: export refuses; the still shows
        // the graph without chroma and the reason label says the
        // graph could not be honoured. Never fake the key.
      }
    }
    if (fx.mask != null) {
      filters.add(fx.mask!.toFfmpegGeqFilter());
      reveal = true;
    }
  }
  final fragments = <String>[];
  var fragmentIndex = 0;
  // Wraps the fragment built by [build] (input -> effected)
  // with the clip's layer-animation strength envelope at
  // [time] when animated; otherwise builds it directly.
  void addFragment(
    core.Clip clip,
    List<String> Function(String input, String output, String scratch) build,
  ) {
    final i = fragmentIndex++;
    final input = 'adj${i}in';
    final output = 'adj${i}out';
    final anim = layerAnimationForClipOrNone(clip);
    final effectOpacity = effectValueAt(
      clip,
      core.KeyframeProperty.effectOpacity,
      time - clip.start,
      clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
    );
    final hasEffectOpacity =
        clip.keyframeTracks[core.KeyframeProperty.effectOpacity]?.isNotEmpty ??
        false;
    if (!anim.isActive && !hasEffectOpacity) {
      fragments.addAll(build(input, output, 'adj$i'));
      return;
    }
    final k =
        evaluateLayerAnimation(anim, clip.duration, time - clip.start).opacity *
        effectOpacity;
    fragments.add('[$input]split=2[adj${i}before][adj${i}fxin]');
    fragments.addAll(build('adj${i}fxin', 'adj${i}fxout', 'adj${i}fx'));
    fragments.addAll(
      strengthEnvelopeChains(
        beforeLabel: 'adj${i}before',
        effectedLabel: 'adj${i}fxout',
        outputLabel: output,
        scratchPrefix: 'adj${i}env',
        width: w,
        height: h,
        fps: project.fps,
        totalSeconds: time.inMicroseconds / 1e6 + 2,
        kExpr: formatFilterNumber(k),
      ),
    );
  }

  // Base clip library stack first (export applies it to the
  // base segment before range/adjustment layers composite).
  if (baseClip != null && _hasPostEffects(baseClip)) {
    final i = fragmentIndex++;
    try {
      fragments.addAll(
        _postEffectChains(
          baseClip,
          inputLabel: 'adj${i}in',
          outputLabel: 'adj${i}out',
          scratchPrefix: 'adj$i',
          width: w,
          height: h,
        ),
      );
    } on StateError {
      // Missing/incompatible plugin: preview shows the frame
      // without it and the layer detail labels it
      // plugin-missing; export refuses naming the plugin.
      fragments.add('[adj${i}in]null[adj${i}out]');
    }
  }
  var rangeDone = false;
  for (final track in project.timeline.tracks) {
    if (track.type != core.TrackType.effect || track.hidden) continue;
    final clip = track.clipAt(time);
    if (clip == null) continue;
    if (isAdjustmentClip(clip)) {
      final settings = adjustmentLayerForClipOrNull(clip);
      if (settings != null && !settings.isNoOp) {
        addFragment(
          clip,
          (input, output, scratch) => adjustmentExportChains(
            settings,
            inputLabel: input,
            outputLabel: output,
            scratchPrefix: scratch,
            startSeconds: 0,
            endSeconds: 86400,
          ),
        );
      }
      continue;
    }
    if (rangeDone) continue;
    rangeDone = true;
    final anim = layerAnimationForClipOrNone(clip);
    if (_hasPostEffects(clip)) {
      addFragment(clip, (input, output, scratch) {
        try {
          return _postEffectChains(
            clip,
            inputLabel: input,
            outputLabel: output,
            scratchPrefix: scratch,
            width: w,
            height: h,
            enable: 'between(t,0,86400)',
          );
        } on StateError {
          return ['[$input]null[$output]'];
        }
      });
      continue;
    }
    final effect = clip.properties['effect'];
    final strength = _propNum(clip, 'effectStrength', 6);
    final linear = <String>[
      if (effect == 'blur')
        'gblur=sigma=${formatFilterNumber(strength.clamp(0.1, 50).toDouble())}'
      else if (effect == 'denoise')
        'nlmeans=s=${formatFilterNumber(strength.clamp(1, 30).toDouble())}'
      else if (effect is String &&
          FilterPreset.values.any((preset) => preset.name == effect))
        ...colourFiltersForParams(FilterPreset.byName(effect).params),
    ];
    if (linear.isEmpty) continue;
    if (anim.isActive ||
        (clip.keyframeTracks[core.KeyframeProperty.effectOpacity]?.isNotEmpty ??
            false)) {
      addFragment(
        clip,
        (input, output, scratch) => ['[$input]${linear.join(',')}[$output]'],
      );
    } else {
      filters.addAll(linear);
    }
  }
  return (
    filters: filters,
    revealBackground: reveal,
    adjustmentFragments: fragments,
  );
}

/// Maps the project canvas (core model) onto the render graph's
/// canvas at [width]x[height] (export preset size, or preview
/// proxy size). One mapping for preview and export, so the canvas
/// transform/background/frame can never drift between them.
RenderCanvas renderCanvasFor(
  core.Project project, {
  required int width,
  required int height,
}) {
  final c = project.canvas;
  return RenderCanvas(
    width: width,
    height: height,
    backgroundColorArgb: c.backgroundColorArgb,
    cropLeft: c.cropLeft,
    cropTop: c.cropTop,
    cropRight: c.cropRight,
    cropBottom: c.cropBottom,
    rotationQuarterTurns: c.rotationQuarterTurns,
    rotationDegrees: c.rotationDegrees,
    flipHorizontal: c.flipHorizontal,
    flipVertical: c.flipVertical,
    zoom: c.zoom,
    panX: c.panX,
    panY: c.panY,
    backgroundKind: CanvasBackgroundKind.values.byName(c.backgroundKind.name),
    backgroundBlurSigma: c.backgroundBlurSigma,
    backgroundImagePath: c.backgroundImagePath,
    backgroundDim: c.backgroundDim,
    frameStyle: CanvasFrameStyle.values.byName(c.frameStyle.name),
    frameWidthFraction: c.frameWidthFraction,
    frameColorArgb: c.frameColorArgb,
  );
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
  final blurProp = clip.properties['blurSigma'];
  final staticBlur = blurProp is num ? blurProp.toDouble() : 0.0;
  final denoiseProp = clip.properties['denoise'];
  final staticDenoise = denoiseProp is num ? denoiseProp.toDouble() : 0.0;
  // Effect-parameter keyframes: one node carries the whole
  // effect stack (tracked parameters animated, the rest at
  // their static values), so the grade node drops its basic
  // brightness/contrast/saturation and no static blur/denoise
  // nodes are added — effect opacity fades the stack as one.
  final effectNode = effectKeyframesNodeForClip(
    clip,
    staticBlur: staticBlur,
    staticDenoise: staticDenoise,
    staticBrightness: grade.adjustment.brightness,
    staticContrast: grade.adjustment.contrast,
    staticSaturation: grade.adjustment.saturation,
  );
  if (effectNode == null) {
    if (!grade.isIdentity) nodes.add(grade);
    if (staticBlur > 0) nodes.add(BlurNode(sigma: staticBlur));
    if (staticDenoise > 0) nodes.add(DenoiseNode(strength: staticDenoise));
  } else {
    final stripped = ColourGradeNode(
      adjustment: grade.adjustment.copyWith(
        brightness: 0,
        contrast: 0,
        saturation: 0,
      ),
      hsl: grade.hsl,
      curves: grade.curves,
      wheels: grade.wheels,
      lutPath: grade.lutPath,
      lutName: grade.lutName,
      lutIntensity: grade.lutIntensity,
    );
    if (!stripped.isIdentity) nodes.add(stripped);
    nodes.add(effectNode);
  }
  // N4b: keyframed/static layer transform (position/scale/
  // rotation/opacity) as one motion node in the shared graph,
  // with layer animation (in/out/combo) merged into its tracks.
  final MotionTransformNode? motionNode;
  try {
    motionNode = motionNodeForClip(clip);
  } on FormatException catch (e) {
    throw StateError(e.message);
  }
  if (motionNode != null) nodes.add(motionNode);
  final volume = clip.baseValues[core.KeyframeProperty.volume] ?? 1.0;
  if (volume != 1.0) {
    nodes.add(AudioNode(volume: volume));
  }
  return RenderGraph(
    source: SourceClip(
      inputPath: asset.uri,
      width: asset.probe.displayWidth ?? project.canvas.width,
      height: asset.probe.displayHeight ?? project.canvas.height,
      // The graph reads source media; clip speed / speed curve is
      // applied as a timestamp retime in the planner. A freeze
      // frame reads exactly one source frame; the compiler loops
      // it for the clip's timeline duration (audio silent).
      duration: clip.freezeFrame
          ? Duration(
              microseconds: (1e6 / (asset.probe.video?.fps ?? project.fps))
                  .ceil(),
            )
          : (speedCurveForClip(clip)?.sourceSpan ?? clip.sourceDuration),
      timelineDuration: clip.duration,
      sourceIn: clip.sourceIn,
      hasAudio: asset.probe.hasAudio,
      fps: asset.probe.video?.fps ?? project.fps.toDouble(),
      reversed: clip.reversed,
      freezeFrame: clip.freezeFrame,
    ),
    canvas: renderCanvasFor(project, width: canvasWidth, height: canvasHeight),
    nodes: nodes,
  );
}

/// `atempo` chain (shared with preview audio, motion_edit.dart).
String _atempoChain(double speed) => atempoChain(speed);

String _seconds(Duration d) => formatFilterNumber(d.inMicroseconds / 1e6);

double _propNum(core.Clip clip, String key, double fallback) {
  final value = clip.properties[key];
  return value is num ? value.toDouble() : fallback;
}

/// N4d effects on [clip], refusing the export on unreadable data
/// (same fail-closed rule as colour grades: never encode without
/// an effect the project asked for).
ClipTrackEffects _effectsFor(core.Clip clip) {
  try {
    return trackEffectsForClip(clip);
  } on Object catch (e) {
    throw StateError(
      'Track effects on clip "${clip.label}" are unreadable ($e). '
      'Reset them in Effects before exporting.',
    );
  }
}

/// Bare `minterpolate` core for optical-flow slow motion (N4d).
/// The tongcut_track tail-padding wrapper resets timestamps, which
/// would break overlay/base segment timing here; the planner's
/// following `fps=` filter duplicates the last synthesized frame
/// to fill the tail instead. Synthesized frames are not captured
/// frames — the Effects sheet carries the package warnings.
String _opticalFlowFilter(int fps) => track.OpticalFlowSettings.balanced
    .frameRateConversionFilter(fps.toDouble());

/// Chromakey+despill filters, refusing when despill was requested
/// but no spill type resolves (package throws StateError).
List<String> _chromaFilters(core.Clip clip, ClipTrackEffects fx) {
  try {
    return fx.chromaKey!.toFfmpegFilters();
  } on StateError catch (e) {
    throw StateError(
      'Chroma key on clip "${clip.label}": ${e.message} '
      'Pick a green/blue key colour or turn spill down in Effects.',
    );
  }
}

/// Volume filter for [clip]'s layer animation on an audio
/// stream whose timestamps are clip-local (t=0 at clip start):
/// the animation opacity component as a per-frame gain, the
/// same envelope the preview mix gain applies. Empty when the
/// clip has no animation. Visual-only presets warn (only their
/// opacity component, if any, reaches the audio).
String _layerAnimVolumeFilter(core.Clip clip, List<String> warnings) {
  final set = _layerAnimFor(clip);
  if (!set.isActive) return '';
  if (layerAnimInVisualOnly(set.animationIn) ||
      layerAnimOutVisualOnly(set.animationOut) ||
      layerAnimComboVisualOnly(set.combo)) {
    warnings.add(
      'Layer animation on "${clip.label}" has visual-only '
      'presets; only the fade/volume part applies to its audio.',
    );
  }
  final expr = layerAnimExpressions(set, clip.duration, localVar: 't');
  if (expr.opacity == '1' || expr.opacity == 'clip(1,0,1)') return '';
  return "volume='${expr.opacity}':eval=frame";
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

  /// In-app rasterised transparent PNGs for SVG shape-sticker
  /// clips, keyed by clip id (see svg_sticker.dart). A shape clip
  /// without its PNG warns and is not composited — never a silent
  /// drop, and never a fake placeholder burned into the export.
  Map<String, String> stickerPngPaths = const {},

  /// In-app rasterised transparent PNG frame sequences for
  /// animated-sticker clips, keyed by clip id (see
  /// animated_sticker.dart). An animated clip without its sequence
  /// refuses the export — never a silent static/drop fallback.
  Map<String, AnimatedStickerSequenceInput> animatedStickerSequences = const {},

  /// Base clips whose beauty was pre-rendered on-device into an
  /// intermediate source (slice 18, beauty_export_prerender.dart).
  /// Those clips do not get the saved-not-applied warning.
  Set<String> beautyPrerenderedClipIds = const {},

  /// Base clips whose cutout effects were segmentation
  /// pre-rendered into an intermediate (slice I,
  /// body_cutout_prerender.dart). Cutout effects on any
  /// other clip refuse the export naming the effect.
  Set<String> segmentationPrerenderedClipIds = const {},

  /// Text burn-in mode (slice E). iOS passes
  /// [TextBurnInMode.prerenderedOverlay] because its bundled
  /// FFmpeg has no drawtext filter; every other platform keeps
  /// drawtext. Overlay mode requires [textOverlayDir]: segment
  /// PNG paths are planned under it and returned in
  /// [ExportPlan.textOverlaySegments] for the caller to rasterise.
  TextBurnInMode textBurnInMode = TextBurnInMode.drawtext,
  String? textOverlayDir,
}) {
  if (textBurnInMode == TextBurnInMode.prerenderedOverlay &&
      (textOverlayDir == null || textOverlayDir.isEmpty)) {
    throw ArgumentError(
      'prerenderedOverlay text burn-in needs a textOverlayDir for '
      'the segment PNGs; refusing to plan text that cannot burn in.',
    );
  }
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
  // Slice 7: an empty template media slot refuses export by name —
  // never a fake placeholder burned in, never a generic broken link.
  final emptySlots = [
    for (final clip in templateSlotClips(project.timeline))
      if (isEmptyTemplateSlot(clip)) clip,
  ];
  if (emptySlots.isNotEmpty) {
    throw StateError(
      'Template ${emptySlots.map(templateSlotName).join(', ')} '
      '${emptySlots.length == 1 ? 'is' : 'are'} empty. Fill every '
      'template slot with your media (Edit > Templates) before '
      'exporting.',
    );
  }

  // Slice 11: media with recorded identity whose file is gone
  // (or changed) refuses export listing every file — relink
  // first. Legacy/fake assets without identity keep the
  // bin-presence refusal in assetFor; the controller gate
  // covers verified-missing legacy media.
  final missingIdentity = <String>[];
  final changedIdentity = <String>[];
  for (final asset in project.mediaAssets) {
    if (!asset.hasIdentity) continue;
    final used = project.timeline.tracks.any(
      (t) => !t.hidden && t.clips.any((c) => c.mediaId == asset.id),
    );
    if (!used) continue;
    final health = core.evaluateMediaHealth(
      asset,
      observeMediaFileSync(asset.uri),
    );
    if (health.isMissing) missingIdentity.add(health.label);
    if (health.availability == core.MediaAvailability.changed) {
      changedIdentity.add(health.label);
    }
  }
  if (missingIdentity.isNotEmpty || changedIdentity.isNotEmpty) {
    throw StateError(
      'Export refused: '
      '${missingIdentity.isNotEmpty ? 'media missing (${missingIdentity.join('; ')}). Relink it in the media bin. ' : ''}'
      '${changedIdentity.isNotEmpty ? 'media changed on disk (${changedIdentity.join('; ')}). Accept or relink it in the media bin.' : ''}',
    );
  }
  // Slice 11: plugin effects resolve or refuse by name.
  for (final track in project.timeline.tracks) {
    if (track.hidden) continue;
    for (final clip in track.clips) {
      if (!hasPluginEffects(clip)) continue;
      final applies =
          track.type == core.TrackType.video ||
          track.type == core.TrackType.overlay ||
          track.type == core.TrackType.effect ||
          (track.type == core.TrackType.sticker && clip.mediaId != null);
      if (!applies) {
        warnings.add(
          'Plugin effects on "${clip.label}" are not applied: '
          'they apply to video, overlay and effect-range clips.',
        );
        continue;
      }
      for (final resolution in pluginResolutionsForClip(clip)) {
        if (!resolution.isOk) {
          throw StateError(
            '${resolution.detail} Remove the effect from '
            '"${clip.label}" or install the plugin before exporting.',
          );
        }
      }
    }
  }

  // N4b transitions between adjacent base clips. Unreadable motion
  // params refuse the export; a legacy transition without motion
  // params is warned, not silently applied or dropped.
  final transitionAfterClip = <String, motion.TransitionInstance>{};
  final transitionCuts = <({Duration cut, Duration duration})>[];
  if (videoTrack != null && !videoTrack.hidden) {
    for (final transition in project.timeline.transitions) {
      final from = videoTrack.clipById(transition.fromClipId);
      final to = videoTrack.clipById(transition.toClipId);
      if (from == null || to == null) continue;
      final motion.TransitionInstance? instance;
      try {
        instance = transitionInstanceFor(transition);
      } on FormatException catch (e) {
        throw StateError(
          'Transition after clip "${from.label}" is unreadable ($e). '
          'Reset it in Edit > Transitions before exporting.',
        );
      }
      if (instance == null) {
        warnings.add(
          'Transition after clip "${from.label}" has no motion '
          'parameters; exported as a hard cut.',
        );
        continue;
      }
      if (to.start != from.end) {
        warnings.add(
          'Transition after clip "${from.label}" no longer joins '
          'adjacent clips; exported as a hard cut.',
        );
        continue;
      }
      final shorter = from.duration < to.duration ? from.duration : to.duration;
      if (transition.duration > shorter) {
        throw StateError(
          'Transition after clip "${from.label}" '
          '(${transition.duration.inMilliseconds}ms) is longer than '
          'the shorter clip; shorten it in Edit > Transitions.',
        );
      }
      transitionAfterClip[from.id] = instance;
      transitionCuts.add((cut: to.start, duration: transition.duration));
    }
  }
  // Export time: xfade overlaps shrink the timeline; layers after
  // a cut shift earlier by the transition lengths before them.
  Duration exportTime(Duration timelineTime) {
    var shift = Duration.zero;
    for (final entry in transitionCuts) {
      if (entry.cut <= timelineTime) shift += entry.duration;
    }
    final shifted = timelineTime - shift;
    return shifted.isNegative ? Duration.zero : shifted;
  }

  // Unreadable speed curves refuse export (never drop the retime).
  // Variable curves retime audio in segments and combine with
  // chunked reverse, so neither warns any more.
  for (final track in project.timeline.tracks) {
    if (track.hidden) continue;
    for (final clip in track.clips) {
      try {
        speedCurveForClip(clip);
      } on FormatException catch (e) {
        throw StateError(
          'Speed curve on clip "${clip.label}" is unreadable ($e). '
          'Reset it in Edit > Speed before exporting.',
        );
      }
      if (hasEffectKeyframes(clip) &&
          track.type != core.TrackType.video &&
          track.type != core.TrackType.overlay &&
          track.type != core.TrackType.effect &&
          !(track.type == core.TrackType.sticker && clip.mediaId != null)) {
        warnings.add(
          'Effect keyframes (${describeEffectKeyframes(clip)}) on '
          '"${clip.label}" are not applied: they apply to video, '
          'overlay and effect-range clips.',
        );
      }
      if (hasEffectKeyframes(clip) &&
          track.type == core.TrackType.effect &&
          clip.keyframeTracks.keys.any(
            (k) =>
                k != core.KeyframeProperty.effectOpacity &&
                core.effectKeyframeProperties.contains(k),
          )) {
        warnings.add(
          'Effect keyframes on effect-range clip "${clip.label}": '
          'only effect opacity fades a range effect/adjustment '
          'layer; blur/grade keyframes belong on the video clip.',
        );
      }
    }
  }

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
          if (clip.mediaId != null ||
              clip.properties['stickerShapeId'] is String ||
              clip.properties['stickerAnimId'] is String ||
              (clip.text ?? '').trim().isNotEmpty) {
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
  final totalExport = exportTime(total);
  // Slice 18: beauty is applied by the on-device pre-render
  // before planning. Warn per clip that was not pre-rendered
  // (detector unavailable, over frame cap, image clip,
  // unreadable data), never drop silently.
  for (final clip in baseClips) {
    if (beautyPrerenderedClipIds.contains(clip.id)) continue;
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
          'not applied in export (face detection unavailable or '
          'beauty pre-render skipped for this clip).',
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
      // N4d: unreadable mask/chroma/blend/PiP/stabilize data
      // refuses the export; effects stored where they cannot
      // apply (blend/PiP off overlay clips, any effect on
      // text/caption/audio/effect clips) warn, never drop.
      final fx = _effectsFor(clip);
      // Motion attach: unreadable data refuses; attach stored where
      // it cannot apply (base/audio/effect/caption) warns.
      final MotionAttach? attach;
      try {
        attach = motionAttachForClip(clip);
      } on FormatException catch (e) {
        throw StateError(
          'Motion track attach on clip "${clip.label}" is '
          'unreadable ($e). Re-track or detach it in Effects > '
          'Motion tracking before exporting.',
        );
      }
      if (attach != null &&
          track.type != core.TrackType.overlay &&
          track.type != core.TrackType.text &&
          track.type != core.TrackType.sticker &&
          !(track.type == core.TrackType.video && track.id != videoTrack?.id)) {
        warnings.add(
          'Motion track attach on "${clip.label}" is not applied: '
          'attach applies to overlay, text and sticker layers.',
        );
      }
      if (attach != null && attach.track.minConfidence < 0.45) {
        warnings.add(
          'Motion track on "${clip.label}" has low-confidence '
          'samples (min ${(attach.track.minConfidence * 100).round()}%); '
          'the layer holds its predicted position there. Correct '
          'at the playhead or re-track with a better seed.',
        );
      }
      if (!fx.isIdentity) {
        final isOverlay =
            track.type == core.TrackType.overlay ||
            (track.type == core.TrackType.video &&
                track.id != videoTrack?.id) ||
            (track.type == core.TrackType.sticker && clip.mediaId != null);
        final isBase =
            track.type == core.TrackType.video && track.id == videoTrack?.id;
        if (!isOverlay && !isBase) {
          warnings.add(
            'Track effects (${fx.describe().join('+')}) on '
            '"${clip.label}" are not applied: masks/chroma/blend/'
            'PiP/stabilize apply to video and overlay clips only.',
          );
        } else if (isBase && (fx.hasBlend || fx.pip != null)) {
          warnings.add(
            'Blend/PiP on base clip "${clip.label}" are not '
            'applied: they composite an overlay over the base. '
            'Mask/chroma/stabilize/optical-flow on the base clip '
            'do apply.',
          );
        }
        if (fx.opticalFlow && clip.speed >= 1 && !clip.freezeFrame) {
          warnings.add(
            'Optical-flow slow motion on "${clip.label}" has no '
            'effect at speed ${clip.speed}x: it synthesizes frames '
            'only when the clip is slowed below 1x.',
          );
        }
      }
      if (grade.hasLut && !File(grade.lutPath!).existsSync()) {
        throw StateError(
          'LUT "${grade.lutName ?? grade.lutPath}" on clip '
          '"${clip.label}" is missing (${grade.lutPath}). '
          'Re-import it in Filters > LUT before exporting.',
        );
      }
      // Adjustment layers: unreadable data or a vanished LUT
      // refuses the export, same fail-closed rule as grades —
      // never encode without a layer the project asked for.
      if (isAdjustmentClip(clip)) {
        final AdjustmentLayerSettings settings;
        try {
          settings = adjustmentLayerForClip(clip)!;
        } on Object catch (e) {
          throw StateError(
            'Adjustment layer "${clip.label}" is unreadable ($e). '
            'Reset it in Filters > Layers before exporting.',
          );
        }
        final layerGrade = settings.grade;
        if (layerGrade.hasLut && !File(layerGrade.lutPath!).existsSync()) {
          throw StateError(
            'LUT "${layerGrade.lutName ?? layerGrade.lutPath}" on '
            'adjustment layer "${clip.label}" is missing '
            '(${layerGrade.lutPath}). Re-import it in Filters > '
            'LUT before exporting.',
          );
        }
        if (settings.enabled && settings.opacity > 0 && layerGrade.isIdentity) {
          warnings.add(
            'Adjustment layer "${clip.label}" has an identity '
            'grade; it changes nothing in this export. Grade it '
            'in Filters (Adjust/HSL/Curves/Wheels/LUT).',
          );
        }
      }
    }
  }
  // N4e: an unknown voice-effect preset refuses the export
  // honestly instead of silently dropping the effect.
  for (final track in project.timeline.tracks) {
    if (track.hidden) continue;
    for (final clip in track.clips) {
      try {
        audioFxFilters(clip);
      } on FormatException catch (e) {
        throw StateError(
          'Audio effect on clip "${clip.label}" is unreadable ($e). '
          'Reset it in Audio > Voice effect before exporting.',
        );
      }
    }
  }
  // Audio-depth-2 loudness: a target without a loudnorm
  // measurement applies no gain and warns (never a guessed gain).
  for (final track in project.timeline.tracks) {
    if (track.hidden) continue;
    for (final clip in track.clips) {
      if (clipLoudnessNeedsMeasure(clip)) {
        warnings.add(
          'Loudness target ${clipLoudnessTargetLufs(clip)} LUFS on '
          '"${clip.label}" has not been measured yet; no loudness '
          'gain is applied in this export. Measure it in Audio > '
          'Loudness first.',
        );
      }
    }
  }
  if (projectLoudnessNeedsMeasure(project)) {
    warnings.add(
      'Project loudness target ${projectLoudnessTargetLufs(project)} '
      'LUFS has not been measured yet; the final mix is exported '
      'without loudness gain. Measure it in Audio > Loudness first.',
    );
  }
  if (project.canvas.backgroundKind == core.CanvasBackgroundKind.image) {
    final path = project.canvas.backgroundImagePath!;
    if (!File(path).existsSync()) {
      throw StateError(
        'Canvas background image is missing ($path). '
        'Pick it again in Canvas > Background before exporting.',
      );
    }
  }
  if (project.canvas.backgroundKind != core.CanvasBackgroundKind.colour &&
      baseClips.any((clip) {
        final fx = _effectsFor(clip);
        return fx.mask != null || fx.chromaKey != null;
      })) {
    warnings.add(
      'Mask/chroma reveal uses the canvas background colour, not '
      'the ${project.canvas.backgroundKind.name} background.',
    );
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
  // Slice E: pre-rendered text segments (overlay mode only).
  final textOverlaySegments = <TextOverlaySegment>[];
  // Canvas image background: one looped input, split per base
  // segment into the compiler's [canvasbg] pads (chain inserted
  // once the segment count is known, below).
  int? canvasBgInputIndex;
  if (project.canvas.backgroundKind == core.CanvasBackgroundKind.image) {
    inputArgs.addAll([
      '-loop',
      '1',
      // Bounded (slice E): an unbounded looped input never reaches
      // EOF, so the demuxer/filtergraph can keep pulling frames
      // past the timeline end — on the in-process iOS encoder
      // that presents as an export that never finishes. The
      // background is only ever trimmed inside the timeline.
      '-t',
      _seconds(totalExport),
      '-framerate',
      '${project.fps}',
      '-i',
      project.canvas.backgroundImagePath!,
    ]);
    canvasBgInputIndex = inputCount++;
  }

  int addInput(media.ProbedMediaAsset asset, core.Clip clip) {
    if (asset.kind == media.MediaKind.image) {
      inputArgs.addAll([
        '-loop',
        '1',
        '-t',
        _seconds(clip.duration),
        // CFR at project fps (see shape-sticker input, K2).
        '-framerate',
        '${project.fps}',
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
  final segmentDurations = <Duration>[];
  final segmentTransitionAfter = <motion.TransitionInstance?>[];
  final hasTransitions = transitionAfterClip.isNotEmpty;
  // acrossfade needs one sample format/layout on both sides.
  final audioFormat = hasTransitions ? ',aformat=channel_layouts=stereo' : '';

  void addGap(Duration gap) {
    if (gap <= Duration.zero) return;
    if (canvasBgInputIndex != null) {
      // Gap over the canvas background image (blur gaps fall back
      // to the background colour: there is no clip to blur).
      chains.add(
        '[canvasbg$segment]trim=0:${_seconds(gap)},setpts=PTS-STARTPTS,'
        'setsar=1,format=yuv420p,fps=${project.fps}[v$segment]',
      );
    } else {
      final bg = project.canvas.backgroundColorArgb & 0xFFFFFF;
      chains.add(
        'color=c=0x${bg.toRadixString(16).padLeft(6, '0')}'
        ':s=${width}x$height:r=${project.fps}'
        ':d=${_seconds(gap)},setsar=1,format=yuv420p,fps=${project.fps}'
        '[v$segment]',
      );
    }
    chains.add(
      'anullsrc=channel_layout=stereo:sample_rate=48000'
      ',atrim=0:${_seconds(gap)},asetpts=PTS-STARTPTS$audioFormat[a$segment]',
    );
    segmentDurations.add(gap);
    segmentTransitionAfter.add(null);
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
        .replaceAll('[bg]', '[bg$segment]')
        .replaceAll('[mfg]', '[mfg$segment]')
        .replaceAll('[mtc]', '[mtc$segment]')
        .replaceAll('[canvasfgin]', '[canvasfgin$segment]')
        .replaceAll('[canvasbgin]', '[canvasbgin$segment]')
        .replaceAll('[canvasfg]', '[canvasfg$segment]')
        .replaceAll('[canvasbg]', '[canvasbg$segment]')
        .replaceAll('[canvasout]', '[canvasout$segment]')
        .replaceAll('[canvasmfg]', '[canvasmfg$segment]')
        .replaceAll('[canvasmbg]', '[canvasmbg$segment]')
        .replaceAll('[rev', '[rev$segment')
        .replaceAll('[arev', '[arev$segment')
        .replaceAll('[fxkf', '[fxkf$segment');
    final storedCurve = speedCurveForClip(clip);
    // Retime: forward clips retime the trimmed stream; reversed
    // clips chunk-reverse first (compiler fragment) and retime
    // the reversed stream at [rev<segment>done], so a variable
    // curve runs in playback order and combines with reverse.
    final retime = clip.freezeFrame
        ? null
        : storedCurve != null
        ? speedCurveSetptsFilter(storedCurve)
        : clip.speed != 1.0
        ? 'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}'
        : null;
    if (retime != null && clip.reversed) {
      filter = filter.replaceFirst(
        '[rev${segment}done]setpts=PTS-STARTPTS',
        '[rev${segment}done]$retime',
      );
    } else if (retime != null) {
      filter = filter.replaceFirst('setpts=PTS-STARTPTS', retime);
    }
    if (baseMuted && compiled.audioLabel != null) {
      filter = filter.replaceFirst(
        'asetpts=PTS-STARTPTS',
        'asetpts=PTS-STARTPTS,volume=0',
      );
    }
    // N4d base-clip effects. Optical-flow slow motion inserts
    // minterpolate before the fps duplication; stabilize/mask/
    // chroma run as a post chain on the canvas-size segment
    // (mask/chroma reveal the canvas background colour).
    final fx = _effectsFor(clip);
    final optical = fx.opticalFlow && clip.speed < 1 && !clip.freezeFrame;
    filter = filter.replaceAll(
      '[vout]',
      '${optical ? ',${_opticalFlowFilter(project.fps)}' : ''}'
          ',fps=${project.fps}[v$segment]',
    );
    final extraAudioChains = <String>[];
    if (compiled.audioLabel != null) {
      // L1/N4e audio tool: per-clip fades (with curve) and the
      // shared EQ/noise/voice chain on base-clip audio too, in
      // the same order the mix chain and preview apply them
      // (volume/fades, resample, processing).
      final fades = fadeFilters(clip).map((f) => ',$f').join();
      final fx = audioFxFilters(clip).map((f) => ',$f').join();
      final animVolume = _layerAnimVolumeFilter(clip, warnings);
      final tail =
          '$fades${animVolume.isEmpty ? '' : ',$animVolume'}'
          ',aresample=48000,aformat=channel_layouts=stereo'
          '$fx$audioFormat[a$segment]';
      if (storedCurve != null && !storedCurve.isConstant && !clip.freezeFrame) {
        // Variable-speed audio: segmented atempo, exact sync at
        // slice boundaries (motion_edit.dart), after the
        // chunked areverse when reversed.
        filter = filter.replaceAll('[aout]', '[aspeedin$segment]');
        extraAudioChains.addAll(
          variableSpeedAudioChains(
            stored: storedCurve,
            inputLabel: 'aspeedin$segment',
            outputLabel: 'aspeedout$segment',
            scratchPrefix: 'aspeed$segment',
          ),
        );
        extraAudioChains.add('[aspeedout$segment]anull$tail');
      } else {
        final speedAudio = (clip.speed != 1.0 && !clip.freezeFrame)
            ? ',${_atempoChain(clip.speed)}'
            : '';
        filter = filter.replaceAll('[aout]', '$speedAudio$tail');
      }
    } else {
      chains.add(
        'anullsrc=channel_layout=stereo:sample_rate=48000'
        ',atrim=0:${_seconds(clip.duration)},asetpts=PTS-STARTPTS'
        '$audioFormat[a$segment]',
      );
    }
    final postFilters = <String>[
      if (fx.stabilize != null) fx.stabilize!.ffmpegFilter(),
      if (fx.chromaKey != null) ..._chromaFilters(clip, fx),
      if (fx.mask != null) fx.mask!.toFfmpegGeqFilter(),
    ];
    final segmentChains = <String>[];
    if (postFilters.isEmpty) {
      segmentChains.add(filter);
    } else if (fx.mask == null && fx.chromaKey == null) {
      segmentChains.add(filter.replaceAll('[v$segment]', '[vraw$segment]'));
      segmentChains.add('[vraw$segment]${postFilters.join(',')}[v$segment]');
    } else {
      segmentChains.add(filter.replaceAll('[v$segment]', '[vraw$segment]'));
      segmentChains.add('[vraw$segment]${postFilters.join(',')}[vfg$segment]');
      final bg = project.canvas.backgroundColorArgb & 0xFFFFFF;
      segmentChains.add(
        'color=c=0x${bg.toRadixString(16).padLeft(6, '0')}'
        ':s=${width}x$height:r=${project.fps}'
        ':d=${_seconds(clip.duration)},format=rgba[vbg$segment]',
      );
      segmentChains.add(
        '[vbg$segment][vfg$segment]overlay=0:0:eof_action=pass'
        ',format=yuv420p,fps=${project.fps}[v$segment]',
      );
    }
    // Effect-library stack on the base clip, after the
    // mask/chroma post chain (preview graph still compiles the
    // identical fragment).
    if (!_hasPostEffects(clip)) {
      chains.addAll(segmentChains);
      chains.addAll(extraAudioChains);
    } else {
      chains.addAll([
        for (final chain in segmentChains)
          chain.replaceAll('[v$segment]', '[vprelib$segment]'),
      ]);
      chains.addAll(
        _postEffectChains(
          clip,
          inputLabel: 'vprelib$segment',
          outputLabel: 'v$segment',
          scratchPrefix: 'baselib$segment',
          width: width,
          height: height,
          segmentationPrerenderedClipIds: segmentationPrerenderedClipIds,
        ),
      );
      chains.addAll(extraAudioChains);
    }
    segmentDurations.add(clip.duration);
    segmentTransitionAfter.add(transitionAfterClip[clip.id]);
    segment++;
    cursor = clip.end;
  }
  if (cursor < total) addGap(total - cursor);
  if (canvasBgInputIndex != null && segment > 0) {
    final renderCanvas = renderCanvasFor(project, width: width, height: height);
    final splitLabels = [for (var i = 0; i < segment; i++) '[canvasbg$i]']
        .join();
    chains.insert(
      0,
      '[$canvasBgInputIndex:v]'
      '${canvasImageBackgroundFilter(renderCanvas, RenderTarget(width, height))},'
      'split=$segment$splitLabels',
    );
  }
  if (!hasTransitions) {
    final concatInputs = [for (var i = 0; i < segment; i++) '[v$i][a$i]']
        .join();
    chains.add('${concatInputs}concat=n=$segment:v=1:a=1[vbase][abase]');
  } else {
    // Pairwise join: xfade/acrossfade where a transition sits,
    // plain concat elsewhere (gaps, hard cuts). Offsets follow
    // tongcut_motion's chain maths on the accumulated stream.
    var accVideo = 'v0';
    var accAudio = 'a0';
    var accDuration = segmentDurations.first;
    for (var i = 1; i < segment; i++) {
      final isLast = i == segment - 1;
      final outVideo = isLast ? 'vbase' : 'vx$i';
      final outAudio = isLast ? 'abase' : 'ax$i';
      final instance = segmentTransitionAfter[i - 1];
      if (instance == null) {
        chains.add(
          '[$accVideo][$accAudio][v$i][a$i]'
          'concat=n=2:v=1:a=1[$outVideo][$outAudio]',
        );
        accDuration += segmentDurations[i];
      } else {
        final offset =
            accDuration.inMicroseconds / 1e6 - instance.durationSeconds;
        final plan = motion.buildXfadeFilter(
          firstLabel: accVideo,
          secondLabel: 'v$i',
          outputLabel: outVideo,
          transition: instance,
          offsetSeconds: offset < 0 ? 0 : offset,
        );
        chains.add(plan.filterComplex);
        warnings.addAll(plan.warnings);
        if (instance.audioCrossfade) {
          chains.add(
            motion.buildAcrossfadeFilter(
              firstLabel: accAudio,
              secondLabel: 'a$i',
              outputLabel: outAudio,
              durationSeconds: instance.durationSeconds,
              curve: instance.audioCurve,
            ),
          );
        } else {
          chains.add('[$accAudio][a$i]concat=n=2:v=0:a=1[$outAudio]');
          warnings.add(
            'Transition audio crossfade disabled; audio butt-joined '
            'and drifts after the cut.',
          );
        }
        accDuration +=
            segmentDurations[i] -
            Duration(microseconds: (instance.durationSeconds * 1e6).round());
      }
      accVideo = outVideo;
      accAudio = outAudio;
    }
    if (segment == 1) {
      chains.add('[v0]null[vbase]');
      chains.add('[a0]anull[abase]');
    }
  }

  // --- Overlay / text / audio layers in track paint order. --------
  final compositedClipIds = <String>[];
  final mixLabels = <String>[];
  final mixSources = <AudioMixSource>[];
  var videoLabel = 'vbase';
  var layer = 0;

  String audioChainFor(
    core.Clip clip,
    media.ProbedMediaAsset asset,
    int inputIndex,
  ) {
    final label = 'am${mixLabels.length}';
    final storedCurve = speedCurveForClip(clip);
    final sourceSpan = clip.freezeFrame
        ? clip.duration
        : (storedCurve?.sourceSpan ?? clip.sourceDuration);
    final head = <String>[
      'atrim=start=${_seconds(clip.sourceIn)}'
          ':end=${_seconds(clip.sourceIn + sourceSpan)}',
      'asetpts=PTS-STARTPTS',
      // Freeze = silence (same rules as the base graph and the
      // preview-audio mix).
      if (clip.freezeFrame) 'volume=0',
    ];
    final tail = <String>[];
    final volume = clip.baseValues[core.KeyframeProperty.volume] ?? 1.0;
    if (volume != 1.0) tail.add('volume=${formatFilterNumber(volume)}');
    tail.addAll(fadeFilters(clip));
    final animVolume = _layerAnimVolumeFilter(clip, warnings);
    if (animVolume.isNotEmpty) tail.add(animVolume);
    tail.add('aresample=48000');
    tail.add('aformat=channel_layouts=stereo');
    // N4e: EQ / noise reduction / voice effect, same chain and
    // position as preview (after fades+resample, before delay).
    tail.addAll(audioFxFilters(clip));
    final delayMs = exportTime(clip.start).inMilliseconds;
    if (delayMs > 0) tail.add('adelay=$delayMs|$delayMs');
    tail.add('apad');
    tail.add('atrim=0:${_seconds(totalExport)}');
    // Chunked areverse first (bounded memory), then the retime:
    // segmented atempo for a variable curve, one atempo chain
    // for a constant speed — curve runs in playback order.
    var current = 'amhead${mixLabels.length}';
    chains.add('[$inputIndex:a]${head.join(',')}[$current]');
    if (clip.reversed && !clip.freezeFrame) {
      final out = 'amrev${mixLabels.length}';
      chains.addAll(
        chunkedReverseChains(
          inputLabel: current,
          outputLabel: out,
          scratchPrefix: 'amrev${mixLabels.length}x',
          durationSeconds: sourceSpan.inMicroseconds / 1e6,
          audio: true,
        ),
      );
      current = out;
    }
    if (storedCurve != null && !storedCurve.isConstant && !clip.freezeFrame) {
      final out = 'amspeed${mixLabels.length}';
      chains.addAll(
        variableSpeedAudioChains(
          stored: storedCurve,
          inputLabel: current,
          outputLabel: out,
          scratchPrefix: 'amspeed${mixLabels.length}x',
        ),
      );
      current = out;
    } else if (clip.speed != 1.0 && !clip.freezeFrame) {
      final out = 'amtempo${mixLabels.length}';
      chains.add('[$current]${_atempoChain(clip.speed)}[$out]');
      current = out;
    }
    chains.add('[$current]${tail.join(',')}[$label]');
    mixLabels.add(label);
    mixSources.add(AudioMixSource(label, duckAmountDb: duckAmountDbOf(clip)));
    return label;
  }

  void compositeOverlay(core.Track track, core.Clip clip) {
    final asset = assetFor(clip);
    final inputIndex = addInput(asset, clip);
    final sourceW = asset.probe.displayWidth ?? width;
    final sourceH = asset.probe.displayHeight ?? height;
    int even(double v) => math.max(2, (v / 2).round() * 2);
    // N4b motion on overlay clips: same tracks/expressions as the
    // base graph, with clip-local time (t - export start).
    final node = motionNodeForClip(clip);
    final tracks = node?.tracks;
    final startExport = exportTime(clip.start);
    final localVar = '(t-${_seconds(startExport)})';
    bool animated(motion.KeyframeTrack? track) =>
        track != null && track.keyframes.length > 1;
    final keyframeScaleAnimated = animated(tracks?.scale);
    final keyframeRotationAnimated = animated(tracks?.rotationDegrees);
    final opacityAnimated = animated(tracks?.opacity);
    final storedCurve = speedCurveForClip(clip);
    // Motion attach: stored track owns centre (and optionally
    // scale/rotation). Keyframed motion or PiP/blend placement
    // would fight it, so those combinations refuse honestly.
    final attach = motionAttachForClip(clip);
    final attachExpr = attach == null
        ? null
        : motionAttachExpressions(attach, exportTimeOf: exportTime);
    final attachScaleAnimated =
        attach != null &&
        attach.followScale &&
        attach.track.samples.any((sample) => sample.scale != 1);
    final attachRotationAnimated =
        attach != null && attach.followRotation && attach.hasRotation;
    if (attach != null &&
        (animated(tracks?.offsetX) ||
            animated(tracks?.offsetY) ||
            animated(tracks?.scale) ||
            animated(tracks?.rotationDegrees))) {
      throw StateError(
        'Motion track attach on clip "${clip.label}" cannot combine '
        'with keyframed position/scale/rotation (the track owns the '
        'placement). Clear the keyframes or detach the track.',
      );
    }
    // N4d track effects on this overlay clip.
    final fx = _effectsFor(clip);
    final pip = fx.pip;
    final blendActive = fx.blendMode != colour.BlendMode.normal;
    final scaleAnimated = keyframeScaleAnimated || attachScaleAnimated;
    final rotationAnimated = keyframeRotationAnimated || attachRotationAnimated;
    if (attach != null && (pip != null || blendActive)) {
      throw StateError(
        'Motion track attach on clip "${clip.label}" cannot combine '
        'with PiP placement or a blend mode (the track owns the '
        'placement). Clear PiP/blend or detach the track.',
      );
    }
    final positionAnimatedEarly =
        animated(tracks?.offsetX) || animated(tracks?.offsetY);
    if (pip != null &&
        (scaleAnimated || positionAnimatedEarly || rotationAnimated)) {
      throw StateError(
        'PiP on clip "${clip.label}" cannot combine with keyframed '
        'or animated scale/position/rotation yet. Clear the PiP '
        'placement, keyframes or layer animation before exporting.',
      );
    }
    if (blendActive && fx.chromaKey != null) {
      throw StateError(
        'Blend mode + chroma key on clip "${clip.label}" cannot '
        'combine: FFmpeg blend ignores alpha, so the key would be '
        'lost. Use one or the other before exporting.',
      );
    }
    if (blendActive &&
        (scaleAnimated ||
            positionAnimatedEarly ||
            rotationAnimated ||
            opacityAnimated ||
            (clip.baseValues[core.KeyframeProperty.rotation] ?? 0) != 0 ||
            (pip?.rotationDegrees ?? 0) != 0)) {
      throw StateError(
        'Blend mode on clip "${clip.label}" needs a static, '
        'unrotated overlay box. Clear rotation/keyframes/layer '
        'animation or the blend mode before exporting.',
      );
    }
    // Freeze reads one frame and loops it; reverse chunk-
    // reverses the trimmed window, then the speed retime runs
    // in playback order (variable curves combine with reverse,
    // same semantics as the base graph). Timestamps re-anchor
    // at the export start.
    final overlayFps = asset.probe.video?.fps ?? project.fps.toDouble();
    final freezeFrames = (clip.duration.inMicroseconds / 1e6 * overlayFps)
        .round();
    final sourceSpan = clip.freezeFrame
        ? Duration(microseconds: (1e6 / overlayFps).ceil())
        : (storedCurve?.sourceSpan ?? clip.sourceDuration);
    final headFilters = <String>[
      'trim=start=${_seconds(clip.sourceIn)}'
          ':end=${_seconds(clip.sourceIn + sourceSpan)}',
      if (clip.freezeFrame) ...[
        'setpts=PTS-STARTPTS',
        if (freezeFrames > 1) 'loop=loop=${freezeFrames - 1}:size=1:start=0',
        'setpts=N/(${formatFilterNumber(overlayFps)}*TB)'
            '+${_seconds(startExport)}/TB',
      ] else if (clip.reversed)
        'setpts=PTS-STARTPTS'
      else if (storedCurve != null)
        speedCurveSetptsFilter(
          storedCurve,
          startOffsetSeconds: startExport.inMicroseconds / 1e6,
        )
      else if (clip.speed == 1.0)
        'setpts=PTS-STARTPTS+${_seconds(startExport)}/TB'
      else
        'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}'
            '+${_seconds(startExport)}/TB',
      if (!clip.reversed) ...[
        if (fx.opticalFlow && clip.speed < 1 && !clip.freezeFrame)
          _opticalFlowFilter(project.fps),
        'fps=${project.fps}',
        if (fx.stabilize != null) fx.stabilize!.ffmpegFilter(),
      ],
    ];
    final filterName = clip.properties['filter'];
    if (filterName is String && filterName.isNotEmpty) {
      headFilters.addAll(
        colourFiltersForParams(FilterPreset.byName(filterName).params),
      );
    }
    // N4a: overlay clips carry the same grade; linear part joins
    // this chain, a partial-intensity LUT splits it (below).
    // Effect-parameter keyframes strip the grade-basic values
    // into the shared effect fragment (as in graphForClip).
    final grade = colourGradeForClip(clip);
    final blur = _propNum(clip, 'blurSigma', 0);
    final denoise = _propNum(clip, 'denoise', 0);
    final effectNode = effectKeyframesNodeForClip(
      clip,
      staticBlur: blur,
      staticDenoise: denoise,
      staticBrightness: grade.adjustment.brightness,
      staticContrast: grade.adjustment.contrast,
      staticSaturation: grade.adjustment.saturation,
    );
    if (effectNode == null) {
      if (!grade.isIdentity) headFilters.addAll(grade.toFfmpegFilters());
      if (blur > 0) {
        headFilters.add('gblur=sigma=${formatFilterNumber(blur)}');
      }
      if (denoise > 0) {
        headFilters.add(
          'nlmeans=s=${formatFilterNumber(denoise.clamp(1, 30))}',
        );
      }
    } else {
      final stripped = ColourGradeNode(
        adjustment: grade.adjustment.copyWith(
          brightness: 0,
          contrast: 0,
          saturation: 0,
        ),
        hsl: grade.hsl,
        curves: grade.curves,
        wheels: grade.wheels,
        lutPath: grade.lutPath,
        lutName: grade.lutName,
        lutIntensity: grade.lutIntensity,
      );
      if (!stripped.isIdentity) {
        headFilters.addAll(stripped.toFfmpegFilters());
      }
    }
    final filters = <String>[];
    // N4d chroma key at source resolution, before scaling, so the
    // alpha edge scales with the frame. Despill runs here too.
    if (fx.chromaKey != null) filters.addAll(_chromaFilters(clip, fx));
    final fitBase = math.min(width / sourceW, height / sourceH);
    final baseW = sourceW * fitBase;
    final baseH = sourceH * fitBase;
    // N4d PiP box (also the blend box). Null pip = fit-and-centre.
    int? pipW;
    int? pipH;
    if (pip != null) {
      pipW = even(width * pip.widthFraction);
      pipH = pip.heightFraction != null
          ? even(height * pip.heightFraction!)
          : even(pipW * sourceH / sourceW);
      filters.add('scale=$pipW:$pipH:flags=lanczos');
      if (pip.flipHorizontal) filters.add('hflip');
      if (pip.flipVertical) filters.add('vflip');
    } else if (scaleAnimated) {
      final scaleExpr = attachScaleAnimated
          ? '${formatFilterNumber(clip.baseValues[core.KeyframeProperty.scale] ?? 1.0)}*(${attachExpr!.scale})'
          : motionTrackExpression(
              tracks!.scale,
              node!.base.scale,
              timeVar: localVar,
            );
      filters.add(
        "scale=w='max(2,trunc(${formatFilterNumber(baseW)}"
        "*($scaleExpr)/2)*2)'"
        ":h='max(2,trunc(${formatFilterNumber(baseH)}"
        "*($scaleExpr)/2)*2)':eval=frame:flags=lanczos",
      );
    } else {
      var scale = clip.baseValues[core.KeyframeProperty.scale] ?? 1.0;
      if (attach != null && attach.followScale) {
        scale *= attach.evaluateAt(clip.start).scale;
      }
      filters.add(
        'scale=${even(baseW * scale)}:${even(baseH * scale)}'
        ':flags=lanczos',
      );
    }
    filters.add('format=rgba');
    if (!blendActive && fx.mask != null) {
      filters.add(fx.mask!.toFfmpegGeqFilter(includeFormat: false));
    }
    if (!blendActive && pip != null && pip.cornerRadiusFraction > 0) {
      filters.add(
        colour.RectMask(
          centreX: 0.5,
          centreY: 0.5,
          width: 1,
          height: 1,
          cornerRadius: math.min(pip.cornerRadiusFraction, 0.5),
          feather: 0.002,
        ).toFfmpegGeqFilter(includeFormat: false),
      );
    }
    final rotation =
        (clip.baseValues[core.KeyframeProperty.rotation] ?? 0.0) +
        (pip?.rotationDegrees ?? 0);
    final hasRotation = rotationAnimated || rotation != 0;
    // Animated scale ALWAYS lands on a fixed canvas before the
    // final overlay (same rule as the render compiler): FFmpeg's
    // overlay resamples a varying-size foreground back to its
    // initial size, so scale-only keyframes exported full-bleed.
    // `pad=...:eval=frame` centres it on a fixed transparent
    // canvas without resampling; overlaying onto a transparent
    // canvas resamples the same way and is not a fix.
    final needsCanvas = scaleAnimated;
    int? overlayCanvasSize;
    final post = <String>[];
    if (opacityAnimated) {
      final opacityExpr = motionTrackExpression(
        tracks!.opacity,
        node!.base.opacity,
        timeVar: '(T-${_seconds(startExport)})',
      );
      post.add(
        "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
        ":a='alpha(X,Y)*clip($opacityExpr,0,1)'",
      );
    } else {
      var opacity = clip.baseValues[core.KeyframeProperty.opacity] ?? 1.0;
      if (pip != null) opacity *= pip.opacity;
      if (!blendActive) opacity *= fx.blendOpacity;
      if (opacity != 1.0) {
        filters.add('colorchannelmixer=aa=${formatFilterNumber(opacity)}');
      }
    }
    if (scaleAnimated && !hasRotation) {
      final maxScale = [
        node?.base.scale ?? 1.0,
        if (tracks?.scale != null)
          for (final key in tracks!.scale!.keyframes) key.value,
        if (attachScaleAnimated)
          for (final sample in attach.track.samples)
            (clip.baseValues[core.KeyframeProperty.scale] ?? 1.0) *
                sample.scale,
      ].reduce(math.max);
      overlayCanvasSize = even(
        math.sqrt(
          math.pow(baseW * maxScale, 2) + math.pow(baseH * maxScale, 2),
        ),
      );
    }
    if (hasRotation) {
      if (!rotationAnimated && !scaleAnimated) {
        final radians = formatFilterNumber(rotation * math.pi / 180);
        filters.add(
          'rotate=$radians'
          ':ow=ceil(rotw($radians)/2)*2'
          ':oh=ceil(roth($radians)/2)*2:c=none',
        );
      } else {
        final maxScale = [
          node?.base.scale ?? 1.0,
          if (tracks?.scale != null)
            for (final key in tracks!.scale!.keyframes) key.value,
        ].reduce(math.max);
        final diag = math.sqrt(
          math.pow(baseW * maxScale, 2) + math.pow(baseH * maxScale, 2),
        );
        final canvas = even(diag);
        final angleExpr = attachRotationAnimated
            ? '${formatFilterNumber(rotation * math.pi / 180)}+(${attachExpr!.rotationRad})'
            : '(${motionTrackExpression(tracks?.rotationDegrees, node?.base.rotationDegrees ?? rotation, timeVar: localVar)})'
                  '*${formatFilterNumber(math.pi / 180)}';
        post.add("rotate='$angleExpr':ow=$canvas:oh=$canvas:c=none");
        overlayCanvasSize = canvas;
      }
    }
    filters.add('setsar=1');
    final ovLabel = 'ov$layer';
    final needsPost = post.isNotEmpty || needsCanvas;
    // Effect-library stack on the overlay clip (preview
    // outline labels it export-applied, like blend/PiP). With
    // animated scale the stream size changes per frame, which
    // split/blend library fragments cannot reinit through, so
    // the stack runs after the fixed-canvas pad instead.
    final hasPost = _hasPostEffects(clip);
    final libraryAfterPost = hasPost && scaleAnimated;
    final needsStage = needsPost || hasPost;
    final lutFragment = grade.lutGraphFragment(
      inputLabel: 'ovgrade$layer',
      outputLabel: needsStage ? 'ovlut$layer' : ovLabel,
      scratchPrefix: 'ovgrade${layer}lut',
    );
    final preLabel = lutFragment != null
        ? 'ovgrade$layer'
        : (needsStage ? 'ovpre$layer' : ovLabel);
    // Head chain (trim/retime/grade), chunked reverse +
    // playback-order retime when reversed, effect-keyframe
    // fragment, then the geometry chain — graph order.
    var headLabel = 'ovhead$layer';
    chains.add('[$inputIndex:v]${headFilters.join(',')}[$headLabel]');
    if (clip.reversed && !clip.freezeFrame) {
      final revOut = 'ovrev$layer';
      chains.addAll(
        chunkedReverseChains(
          inputLabel: headLabel,
          outputLabel: revOut,
          scratchPrefix: 'ovrev${layer}x',
          durationSeconds: sourceSpan.inMicroseconds / 1e6,
        ),
      );
      final retime = storedCurve != null
          ? speedCurveSetptsFilter(
              storedCurve,
              startOffsetSeconds: startExport.inMicroseconds / 1e6,
            )
          : clip.speed == 1.0
          ? 'setpts=PTS-STARTPTS+${_seconds(startExport)}/TB'
          : 'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}'
                '+${_seconds(startExport)}/TB';
      final postReverse = <String>[
        retime,
        if (fx.opticalFlow && clip.speed < 1) _opticalFlowFilter(project.fps),
        'fps=${project.fps}',
        if (fx.stabilize != null) fx.stabilize!.ffmpegFilter(),
      ];
      final retimed = 'ovretime$layer';
      chains.add('[$revOut]${postReverse.join(',')}[$retimed]');
      headLabel = retimed;
    }
    if (effectNode != null && !effectNode.isIdentity) {
      final fxOut = 'ovfxkf$layer';
      chains.addAll(
        effectKeyframeChains(
          effectNode,
          inputLabel: headLabel,
          outputLabel: fxOut,
          scratchPrefix: 'ovfxkf${layer}x',
          timeOffsetSeconds: startExport.inMicroseconds / 1e6,
        ),
      );
      headLabel = fxOut;
    }
    chains.add(
      '[$headLabel]${filters.isEmpty ? 'null' : filters.join(',')}'
      '[$preLabel]',
    );
    var currentLabel = preLabel;
    if (lutFragment != null) {
      chains.add(lutFragment);
      currentLabel = needsStage ? 'ovlut$layer' : ovLabel;
    }
    if (hasPost && !libraryAfterPost) {
      final libOut = needsPost ? 'ovlib$layer' : ovLabel;
      chains.addAll(
        _postEffectChains(
          clip,
          inputLabel: currentLabel,
          outputLabel: libOut,
          scratchPrefix: 'ovlib$layer',
          width: pipW ?? even(baseW),
          height: pipH ?? even(baseH),
        ),
      );
      currentLabel = libOut;
    }
    if (needsPost) {
      final canvasFilters = <String>[
        if (needsCanvas)
          'pad=${overlayCanvasSize ?? even(math.max(baseW, baseH))}'
              ':${overlayCanvasSize ?? even(math.max(baseW, baseH))}'
              ':(ow-iw)/2:(oh-ih)/2:color=black@0:eval=frame',
        ...post,
      ];
      final postOut = libraryAfterPost ? 'ovpost$layer' : ovLabel;
      chains.add('[$currentLabel]${canvasFilters.join(',')}[$postOut]');
      currentLabel = postOut;
    }
    if (libraryAfterPost) {
      final canvas = overlayCanvasSize ?? even(math.max(baseW, baseH));
      chains.addAll(
        _postEffectChains(
          clip,
          inputLabel: currentLabel,
          outputLabel: ovLabel,
          scratchPrefix: 'ovlib$layer',
          width: canvas,
          height: canvas,
        ),
      );
    }
    final posXExpr = motionTrackExpression(
      tracks?.offsetX,
      node?.base.offsetX ??
          (clip.baseValues[core.KeyframeProperty.positionX] ?? 0.0),
      timeVar: localVar,
    );
    final posYExpr = motionTrackExpression(
      tracks?.offsetY,
      node?.base.offsetY ??
          (clip.baseValues[core.KeyframeProperty.positionY] ?? 0.0),
      timeVar: localVar,
    );
    final outLabel = 'vc${layer++}';
    final positionAnimated =
        animated(tracks?.offsetX) || animated(tracks?.offsetY);
    final endExport = exportTime(clip.end);
    if (blendActive) {
      // N4d blend modes: pad the overlay box to a full-canvas top
      // frame, blend with the frame below, then composite only
      // the box region of the blended result back over the
      // original (blend ignores alpha and would otherwise apply
      // to the padded area too). Alpha mask / PiP corner radius
      // apply to the blended crop, where alpha-over honours them.
      final scale = clip.baseValues[core.KeyframeProperty.scale] ?? 1.0;
      final boxW = pipW ?? even(baseW * scale);
      final boxH = pipH ?? even(baseH * scale);
      final boxX = pip != null
          ? (pip.x * width).round()
          : ((width - boxW) / 2 + (node?.base.offsetX ?? 0) * width).round();
      final boxY = pip != null
          ? (pip.y * height).round()
          : ((height - boxH) / 2 + (node?.base.offsetY ?? 0) * height).round();
      final cropX = math.max(0, -boxX);
      final cropY = math.max(0, -boxY);
      final visW = math.min(boxW - cropX, width - math.max(0, boxX));
      final visH = math.min(boxH - cropY, height - math.max(0, boxY));
      if (visW <= 0 || visH <= 0) {
        warnings.add(
          'Blend overlay "${clip.label}" is fully off-canvas; '
          'nothing composited for it.',
        );
        chains.add('[$videoLabel]null[$outLabel]');
      } else {
        final padX = math.max(0, boxX);
        final padY = math.max(0, boxY);
        final topFilters = <String>[
          if (cropX > 0 || cropY > 0 || visW < boxW || visH < boxH)
            'crop=$visW:$visH:$cropX:$cropY',
          'pad=$width:$height:$padX:$padY:color=black@0',
          'format=rgba',
          // tpad re-bases at the first frame's PTS, so shift to
          // zero first: transparent 0..start, content start..end
          // (slice E; without the shift content lands a full
          // start-duration late and never shows).
          if (startExport > Duration.zero) ...[
            'setpts=PTS-${_seconds(startExport)}/TB',
            'tpad=start_mode=add'
                ':start_duration=${_seconds(startExport)}'
                ':color=black@0',
          ],
          if (totalExport > endExport)
            'tpad=stop_mode=add'
                ':stop_duration=${_seconds(totalExport - endExport)}'
                ':color=black@0',
          'fps=${project.fps}',
        ];
        chains.add('[$ovLabel]${topFilters.join(',')}[ovtop$layer]');
        chains.add(
          '[$videoLabel]format=rgba,split=2'
          '[ovbotA$layer][ovbotB$layer]',
        );
        final String blendFilter;
        try {
          var opacity = fx.blendOpacity;
          opacity *= clip.baseValues[core.KeyframeProperty.opacity] ?? 1.0;
          if (pip != null) opacity *= pip.opacity;
          blendFilter = colour.blendModeFfmpegFilter(
            fx.blendMode,
            opacity: opacity.clamp(0, 1).toDouble(),
          );
        } on UnsupportedError catch (e) {
          throw StateError(
            'Blend mode on clip "${clip.label}": ${e.message} '
            'Pick another blend mode in Effects before exporting.',
          );
        }
        chains.add(
          '[ovtop$layer][ovbotA$layer]$blendFilter:shortest=1'
          '[ovbl$layer]',
        );
        final cropFilters = <String>[
          'crop=$visW:$visH:$padX:$padY',
          'format=rgba',
          if (fx.mask != null) fx.mask!.toFfmpegGeqFilter(includeFormat: false),
          if (pip != null && pip.cornerRadiusFraction > 0)
            colour.RectMask(
              centreX: 0.5,
              centreY: 0.5,
              width: 1,
              height: 1,
              cornerRadius: math.min(pip.cornerRadiusFraction, 0.5),
              feather: 0.002,
            ).toFfmpegGeqFilter(includeFormat: false),
        ];
        chains.add('[ovbl$layer]${cropFilters.join(',')}[ovbc$layer]');
        chains.add(
          '[ovbotB$layer][ovbc$layer]overlay=x=$padX:y=$padY'
          ":enable='between(t,${_seconds(startExport)},"
          "${_seconds(endExport)})'"
          ':eof_action=pass[$outLabel]',
        );
      }
    } else {
      // Slice E hang fix: the overlay secondary's timestamps start
      // at the clip start, so framesync queues main-stream frames
      // until the first secondary frame arrives. On a complex
      // timeline with a late overlay that queue grows without
      // bound (memory blow-up / apparent hang, worst on the
      // in-process iOS encoder). tpad transparent frames from
      // t=0 to the timeline end (the blend path already did this)
      // so both streams are present for the whole export;
      // `enable` still gates visibility to the clip range.
      final ovPadLabel = 'ovpad$layer';
      chains.add(
        '[$ovLabel]format=rgba'
        // setpts to zero before tpad (tpad re-bases at first PTS;
        // see blend path) so content stays at start..end.
        '${startExport > Duration.zero ? ',setpts=PTS-${_seconds(startExport)}/TB,tpad=start_mode=add:start_duration=${_seconds(startExport)}:color=black@0' : ''}'
        '${totalExport > endExport ? ',tpad=stop_mode=add:stop_duration=${_seconds(totalExport - endExport)}:color=black@0' : ''}'
        ',fps=${project.fps}[$ovPadLabel]',
      );
      if (pip != null) {
        chains.add(
          '[$videoLabel][$ovPadLabel]'
          'overlay=x=${(pip.x * width).round()}'
          ':y=${(pip.y * height).round()}'
          ":enable='between(t,${_seconds(startExport)},"
          "${_seconds(endExport)})'"
          ':eof_action=pass[$outLabel]',
        );
      } else if (attach != null) {
        // Attached centre owns placement; base offset composes.
        final baseOffsetX = node?.base.offsetX ?? 0;
        final baseOffsetY = node?.base.offsetY ?? 0;
        chains.add(
          '[$videoLabel][$ovPadLabel]'
          "overlay=x='(${attachExpr!.centreX}+${formatFilterNumber(baseOffsetX)})*$width-overlay_w/2'"
          ":y='(${attachExpr.centreY}+${formatFilterNumber(baseOffsetY)})*$height-overlay_h/2'"
          ":enable='between(t,${_seconds(startExport)},${_seconds(endExport)})'"
          ':eof_action=pass[$outLabel]',
        );
      } else {
        chains.add(
          '[$videoLabel][$ovPadLabel]'
          '${positionAnimated ? "overlay=x='(main_w-overlay_w)/2+($posXExpr)*$width':y='(main_h-overlay_h)/2+($posYExpr)*$height'" : 'overlay=x=(main_w-overlay_w)/2+${formatFilterNumber((node?.base.offsetX ?? 0) * width)}:y=(main_h-overlay_h)/2+${formatFilterNumber((node?.base.offsetY ?? 0) * height)}'}'
          ":enable='between(t,${_seconds(startExport)},${_seconds(endExport)})'"
          ':eof_action=pass[$outLabel]',
        );
      }
    }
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
    // Resolve the bundled font identity in both modes: drawtext
    // needs its file path, the overlay rasteriser needs its id.
    final fontIdProp = clip.properties['fontId'];
    var resolvedFont = fontForText(
      text,
      fontId: fontIdProp is String ? fontIdProp : null,
      bold: clip.properties['fontBold'] == true,
    );
    // One font, no fallback chain: Indic text under a Latin preset
    // font would burn in as tofu, so the detected script wins over
    // the stored fontId (N4c, both modes).
    final script = detectTextScript(text);
    if ((script == 'gurmukhi' || script == 'devanagari') &&
        resolvedFont.script != script) {
      resolvedFont = fontForText(
        text,
        bold: clip.properties['fontBold'] == true,
      );
    }
    if (fontFile == null && bundledFontPaths.isNotEmpty) {
      fontFile = bundledFontPaths[resolvedFont.id];
    }
    if (textBurnInMode == TextBurnInMode.drawtext &&
        (fontFile == null || fontFile.isEmpty)) {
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
    String argbValue(int value) =>
        '0x${(value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'
        '@${formatFilterNumber(((value >> 24) & 0xFF) / 255)}';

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

    // Text animation + lyrics (own presets): unreadable stored data
    // refuses the export, never silently drops the animation.
    final textanim.TextAnimationSet animSet;
    final textanim.LyricsSettings? lyrics;
    final TextDecoration decoration;
    try {
      decoration = textDecorationForClip(clip);
      animSet = textAnimationForClip(clip);
      lyrics = track.type == core.TrackType.caption
          ? lyricsForClip(clip)
          : null;
    } on FormatException catch (e) {
      throw StateError(e.message);
    }
    final exportStart = exportTime(clip.start);
    final exportEnd = exportTime(clip.end);
    final exportDuration = exportEnd - exportStart;
    final anim = textanim.buildTextAnimFfmpeg(
      animSet,
      clipStart: exportStart,
      clipDuration: exportDuration,
      canvasHeightPx: height.toDouble(),
    );
    // Layer animation (in/out/combo) composes with the text
    // animation: offsets add, opacity/scale multiply. Rotation
    // presets cannot burn into drawtext — refuse honestly
    // (the sheet disables them for text layers). Library
    // effects likewise do not apply to drawtext layers.
    final layerAnim = _layerAnimFor(clip);
    if (layerAnim.rotates) {
      throw StateError(
        'Layer animation on text clip "${clip.label}" rotates; '
        'drawtext cannot rotate. Pick a non-rotation preset in '
        'Effects > Animation before exporting.',
      );
    }
    if (_libraryFor(clip).isNotEmpty) {
      throw StateError(
        'Effect-library effects on text clip "${clip.label}" '
        'cannot apply to a drawtext layer. Remove them in '
        'Effects before exporting.',
      );
    }
    final layerExpr = layerAnimExpressions(
      layerAnim,
      exportDuration,
      localVar: '(t-${_seconds(exportStart)})',
    );
    // Motion attach (text/sticker-word layers): tracked centre owns
    // x/y, follow-scale multiplies fontsize. Drawtext cannot
    // rotate, so follow-rotation with a rotating track refuses.
    final attach = motionAttachForClip(clip);
    if (attach != null && attach.followRotation && attach.hasRotation) {
      throw StateError(
        'Motion track attach on text clip "${clip.label}" follows '
        'rotation, but drawtext cannot rotate. Turn off '
        'follow-rotation in Effects > Motion tracking.',
      );
    }
    final attachExpr = attach == null
        ? null
        : motionAttachExpressions(attach, exportTimeOf: exportTime);

    String xExprFor() => attach != null
        ? '(${attachExpr!.centreX})*w-text_w/2'
        : switch (align) {
            'center' || 'justify' => '(w-text_w)/2',
            'right' => 'w-text_w-$marginX',
            'left' => '$marginX',
            _ => '$x',
          };
    String yExprFor(int i, int count, int legacyY) => attach != null
        ? '(${attachExpr!.centreY})*h-text_h/2+${((i - (count - 1) / 2) * lineHeight).round()}'
        : switch (position) {
            'top' => '${marginY + i * lineHeight}',
            'center' =>
              '(h-text_h)/2+${((i - (count - 1) / 2) * lineHeight).round()}',
            'bottom' => 'h-text_h-$marginY-${(count - 1 - i) * lineHeight}',
            _ => '$legacyY',
          };

    // One drawtext chain link. With no animation/lyrics this emits
    // the exact legacy filter; animation adds alpha=/fontsize=
    // expressions and x/y offsets from the shared formulas the
    // preview overlay evaluates at the playhead.
    void emitPass(
      String line, {
      required String xExpr,
      required String yExpr,
      String? fontColor,
      double alphaMultiplier = 1,
      required Duration segStart,
      required Duration segEnd,
      int glowBorderPx = 0,
      bool backgroundPass = false,
    }) {
      final isGlowPass = glowBorderPx > 0;
      if (line.isEmpty || segEnd <= segStart) return;
      final buffer = StringBuffer('drawtext=');
      if (fontFile != null && fontFile.isNotEmpty) {
        buffer.write("fontfile='${escapeFilterQuoted(fontFile)}':");
      }
      buffer
        ..write("text='${escapeFilterQuoted(line)}'")
        ..write(':expansion=none')
        ..write(
          anim.scaleExpr == '1' &&
                  !layerAnim.isActive &&
                  !(attach?.followScale ?? false)
              ? ':fontsize=$fontSize'
              : ":fontsize='$fontSize*(${anim.scaleExpr})"
                    "${layerAnim.isActive ? '*(${layerExpr.scale})' : ''}"
                    "${(attach?.followScale ?? false) ? '*(${attachExpr!.scale})' : ''}'",
        )
        ..write(':fontcolor=${fontColor ?? color}');
      if (anim.alphaExpr != '1' ||
          alphaMultiplier != 1 ||
          layerAnim.isActive ||
          isGlowPass) {
        buffer.write(
          ":alpha='${formatFilterNumber(alphaMultiplier)}*(${anim.alphaExpr})"
          "${layerAnim.isActive ? '*(${layerExpr.opacity})' : ''}'",
        );
      }
      var fullX = anim.xOffsetExpr == '0'
          ? xExpr
          : '$xExpr+(${anim.xOffsetExpr})';
      var fullY = anim.yOffsetExpr == '0'
          ? yExpr
          : '$yExpr+(${anim.yOffsetExpr})';
      if (layerAnim.isActive) {
        fullX = '$fullX+(${layerExpr.dx})*$width';
        fullY = '$fullY+(${layerExpr.dy})*$height';
      }
      // Animation offsets contain commas (clip(...)) — quote the
      // expressions then; legacy unanimated x/y stay byte-identical.
      String quoted(String expr) => expr.contains(',') ? "'$expr'" : expr;
      buffer.write(':x=${quoted(fullX)}:y=${quoted(fullY)}');
      if (isGlowPass) {
        // Glow pass: the same glyphs in the glow colour with a wide
        // border, behind the main pass. drawtext has no glow/blur
        // option; layered passes (see emit) build the halo the
        // preview shows as a blurred shadow of the same radius,
        // colour and opacity.
        buffer.write(
          ':borderw=$glowBorderPx'
          ':bordercolor=${argbValue(decoration.glowColorArgb | 0xFF000000)}',
        );
      } else if (backgroundPass) {
        // Background box as its own first pass (transparent glyphs)
        // so the glow halo draws over the box and under the text,
        // like the preview's box + blurred shadow.
        if (decoration.backgroundEnabled) {
          final boxColor =
              clip.properties.containsKey('textBackgroundColorArgb') ||
                  clip.properties.containsKey('textBoxColorArgb')
              ? argbValue(decoration.backgroundColorArgb)
              : 'black@0.5';
          final boxBorder = decoration.backgroundPaddingFraction == null
              ? 8
              : (decoration.backgroundPaddingFraction! * height).round();
          buffer.write(':box=1:boxcolor=$boxColor:boxborderw=$boxBorder');
        }
      } else {
        final strokeWidth = decoration.strokeEnabled
            ? (decoration.strokeWidthFraction * height).round()
            : 0;
        if (strokeWidth > 0) {
          buffer.write(
            ':borderw=$strokeWidth'
            ':bordercolor=${argbValue(decoration.strokeColorArgb)}',
          );
        }
        final shadowX = decoration.shadowEnabled
            ? (decoration.shadowXFraction * height).round()
            : 0;
        final shadowY = decoration.shadowEnabled
            ? (decoration.shadowYFraction * height).round()
            : 0;
        if (shadowX != 0 || shadowY != 0) {
          buffer.write(
            ':shadowx=$shadowX:shadowy=$shadowY'
            ':shadowcolor=${argbValue(decoration.shadowColorArgb)}',
          );
        }
      }
      buffer.write(
        ":enable='between(t,${_seconds(segStart)},${_seconds(segEnd)})'",
      );
      final outLabel = 'vc${layer++}';
      chains.add('[$videoLabel]$buffer[$outLabel]');
      videoLabel = outLabel;
    }

    // Slice E overlay mode: one segment PNG per logical line,
    // decoration baked in by the rasteriser, animation alpha/
    // scale/offset evaluated per frame in the graph with the
    // identical expressions drawtext would have used. The PNG
    // input loops from t=0 bounded to the timeline (never a
    // setpts-shifted secondary stream: framesync would queue the
    // main stream until the segment start — the complex-timeline
    // stall this slice fixes) and `enable` gates visibility.
    void emitOverlay(
      String line, {
      required String xExpr,
      required String yExpr,
      String? fontColor,
      double alphaMultiplier = 1,
      required Duration segStart,
      required Duration segEnd,
    }) {
      if (textOverlaySegments.length >= 1024) {
        throw StateError(
          'Text clip "${clip.label}" would need more than 1024 '
          'pre-rendered text segments; export refused rather than '
          'building an unbounded filter graph. Shorten the '
          'typewriter/lyrics text or split the clip.',
        );
      }
      // fontColor override (lyrics highlight) is an FFmpeg
      // 0xRRGGBB@alpha string; bake it back to ARGB for the PNG.
      var segmentArgb = argb;
      if (fontColor != null) {
        final match = RegExp(r'^0x([0-9A-Fa-f]{6})(?:@([0-9.]+))?$')
            .firstMatch(fontColor);
        if (match != null) {
          final rgb = int.parse(match.group(1)!, radix: 16);
          final alpha = ((double.tryParse(match.group(2) ?? '1') ?? 1) * 255)
              .round()
              .clamp(0, 255);
          segmentArgb = (alpha << 24) | rgb;
        }
      }
      final index = textOverlaySegments.length;
      final segmentPath = '$textOverlayDir/text-$index.png';
      textOverlaySegments.add(
        TextOverlaySegment(
          clipId: clip.id,
          index: index,
          path: segmentPath,
          text: line,
          fontId: resolvedFont.id,
          bold: resolvedFont.isBold,
          fontSizePx: fontSize,
          colorArgb: segmentArgb,
          alphaMultiplier: alphaMultiplier,
          decoration: decoration,
          canvasWidth: width,
          canvasHeight: height,
          start: segStart,
          end: segEnd,
        ),
      );
      inputArgs.addAll([
        '-loop',
        '1',
        '-t',
        _seconds(totalExport),
        '-framerate',
        '${project.fps}',
        '-i',
        segmentPath,
      ]);
      final inputIndex = inputCount++;
      final pad = textOverlayPadPx(decoration, height);
      // Translate drawtext geometry to overlay geometry:
      // text_w/text_h -> overlay_w/overlay_h, w/h -> main_w/main_h.
      String overlayExpr(String expr) => expr
          .replaceAll('text_w', 'overlay_w')
          .replaceAll('text_h', 'overlay_h')
          .replaceAll(RegExp(r'(?<![A-Za-z_])w(?![A-Za-z_])'), 'main_w')
          .replaceAll(RegExp(r'(?<![A-Za-z_])h(?![A-Za-z_])'), 'main_h');
      var fullX = overlayExpr(xExpr);
      var fullY = overlayExpr(yExpr);
      if (anim.xOffsetExpr != '0') fullX = '$fullX+(${anim.xOffsetExpr})';
      if (anim.yOffsetExpr != '0') fullY = '$fullY+(${anim.yOffsetExpr})';
      if (layerAnim.isActive) {
        fullX = '$fullX+(${layerExpr.dx})*$width';
        fullY = '$fullY+(${layerExpr.dy})*$height';
      }
      final scaleParts = <String>[
        if (anim.scaleExpr != '1') '(${anim.scaleExpr})',
        if (layerAnim.isActive) '(${layerExpr.scale})',
        if (attach?.followScale ?? false) '(${attachExpr!.scale})',
      ];
      final scaleExpr = scaleParts.isEmpty ? null : scaleParts.join('*');
      final alphaParts = <String>[
        if (anim.alphaExpr != '1') '(${anim.alphaExpr})',
        if (layerAnim.isActive) '(${layerExpr.opacity})',
      ];
      final filters = <String>['format=rgba'];
      if (scaleExpr != null) {
        filters.add(
          "scale=w='max(2,trunc(iw*($scaleExpr)/2)*2)'"
          ":h='max(2,trunc(ih*($scaleExpr)/2)*2)':eval=frame",
        );
      }
      if (alphaParts.isNotEmpty) {
        filters.add(
          "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
          ":a='alpha(X,Y)*clip(${alphaParts.join('*')},0,1)'",
        );
      }
      final outLabel = 'vc${layer++}';
      final enable =
          ":enable='between(t,${_seconds(segStart)},${_seconds(segEnd)})'"
          ':eof_action=pass';
      if (scaleExpr == null) {
        chains.add(
          '[$inputIndex:v]${filters.join(',')},fps=${project.fps}'
          '[txt$index]',
        );
        chains.add(
          "[$videoLabel][txt$index]overlay=x='$fullX-$pad'"
          ":y='$fullY-$pad'$enable[$outLabel]",
        );
      } else {
        // Varying-size foreground: overlay would resample it back
        // to its initial size, so pad to a fixed canvas at the
        // animated position first (same rule as overlay clips),
        // then overlay at the clamped remainder.
        final posX = '$fullX-$pad*($scaleExpr)';
        final posY = '$fullY-$pad*($scaleExpr)';
        filters.add(
          "pad=w='max($width,iw)':h='max($height,ih)'"
          ":x='max(0,$posX)':y='max(0,$posY)':color=black@0:eval=frame",
        );
        chains.add(
          '[$inputIndex:v]${filters.join(',')},fps=${project.fps}'
          '[txt$index]',
        );
        chains.add(
          "[$videoLabel][txt$index]overlay=x='min(0,$posX)'"
          ":y='min(0,$posY)'$enable[$outLabel]",
        );
      }
      videoLabel = outLabel;
    }

    // One logical line: glow passes first (widest, faintest halo
    // layer first so intensity builds toward the glyphs), then the
    // main pass carrying background/stroke/shadow. Every pass shares
    // position, timing, animation and alpha, so glow follows
    // typewriter/lyrics segments and fades with the text.
    void emit(
      String line, {
      required String xExpr,
      required String yExpr,
      String? fontColor,
      double alphaMultiplier = 1,
      required Duration segStart,
      required Duration segEnd,
    }) {
      if (line.isEmpty || segEnd <= segStart) return;
      if (textBurnInMode == TextBurnInMode.prerenderedOverlay) {
        emitOverlay(
          line,
          xExpr: xExpr,
          yExpr: yExpr,
          fontColor: fontColor,
          alphaMultiplier: alphaMultiplier,
          segStart: segStart,
          segEnd: segEnd,
        );
        return;
      }
      if (decoration.backgroundEnabled) {
        emitPass(
          line,
          xExpr: xExpr,
          yExpr: yExpr,
          fontColor: '0x000000@0',
          alphaMultiplier: alphaMultiplier,
          segStart: segStart,
          segEnd: segEnd,
          backgroundPass: true,
        );
      }
      final glowRadiusPx = decoration.glowEnabled
          ? (decoration.glowRadiusFraction * height).round()
          : 0;
      if (glowRadiusPx > 0) {
        final glowAlpha = ((decoration.glowColorArgb >> 24) & 0xFF) / 255;
        for (final (border, weight) in <(int, double)>[
          (glowRadiusPx, 0.5),
          ((glowRadiusPx * 2 / 3).ceil(), 0.65),
          ((glowRadiusPx / 3).ceil(), 0.8),
        ]) {
          emitPass(
            line,
            xExpr: xExpr,
            yExpr: yExpr,
            fontColor: argbValue(decoration.glowColorArgb | 0xFF000000),
            alphaMultiplier: alphaMultiplier * glowAlpha * weight,
            segStart: segStart,
            segEnd: segEnd,
            glowBorderPx: border,
          );
        }
      }
      emitPass(
        line,
        xExpr: xExpr,
        yExpr: yExpr,
        fontColor: fontColor,
        alphaMultiplier: alphaMultiplier,
        segStart: segStart,
        segEnd: segEnd,
      );
    }

    final lyricsOn = lyrics != null && lyrics.enabled;
    if (lyricsOn) {
      // Lyrics highlight from manual captions: current line in the
      // highlight colour, neighbours dimmed — the same
      // lyricsLinesFor the preview overlay renders. A multi-line
      // cue highlights line by line across its duration (one
      // segment per line); a single-line cue shows prev/current/
      // next caption lines around the anchor.
      final highlight = lyrics.highlightColor.toFfmpeg();
      final neighbours = captionNeighbours(track, clip);
      final cueLines = lines
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (cueLines.length > 1) {
        for (var seg = 0; seg < cueLines.length; seg++) {
          final segStart =
              exportStart +
              Duration(
                microseconds:
                    (exportDuration.inMicroseconds * seg / cueLines.length)
                        .round(),
              );
          final segEnd = seg == cueLines.length - 1
              ? exportEnd
              : exportStart +
                    Duration(
                      microseconds:
                          (exportDuration.inMicroseconds *
                                  (seg + 1) /
                                  cueLines.length)
                              .round(),
                    );
          final rendered = textanim.lyricsLinesFor(
            settings: lyrics,
            currentText: text,
            previousText: neighbours.previous,
            nextText: neighbours.next,
            clipDuration: clip.duration,
            localTime: Duration(
              microseconds:
                  (clip.duration.inMicroseconds * (seg + 0.5) / cueLines.length)
                      .round(),
            ),
          );
          var legacyY = y;
          for (var i = 0; i < rendered.length; i++) {
            emit(
              rendered[i].text,
              xExpr: xExprFor(),
              yExpr: yExprFor(i, rendered.length, legacyY),
              fontColor: rendered[i].highlighted ? highlight : null,
              alphaMultiplier: rendered[i].highlighted ? 1 : lyrics.dimOpacity,
              segStart: segStart,
              segEnd: segEnd,
            );
            legacyY += lineHeight;
          }
        }
      } else {
        final rendered = textanim.lyricsLinesFor(
          settings: lyrics,
          currentText: text,
          previousText: neighbours.previous,
          nextText: neighbours.next,
          clipDuration: clip.duration,
          localTime: Duration.zero,
        );
        final gap = (lineHeight * 1.15).round();
        for (final line in rendered) {
          final offset = switch (line.role) {
            textanim.LyricsLineRole.previous => -gap,
            textanim.LyricsLineRole.current => 0,
            textanim.LyricsLineRole.next => gap,
          };
          final baseY = yExprFor(0, 1, y);
          emit(
            line.text,
            xExpr: xExprFor(),
            yExpr: offset == 0
                ? baseY
                : '$baseY${offset > 0 ? '+' : ''}$offset',
            fontColor: line.highlighted ? highlight : null,
            alphaMultiplier: line.highlighted ? 1 : lyrics.dimOpacity,
            segStart: exportStart,
            segEnd: exportEnd,
          );
        }
      }
    } else if (animSet.hasTypewriter) {
      // Stepped reveal/erase segments (same prefixes the preview
      // shows), each line of the prefix at its legacy position.
      final segments = textanim.typewriterSegments(
        animSet,
        text: text,
        clipStart: exportStart,
        clipDuration: exportDuration,
      )!;
      for (final segment in segments) {
        final segLines = segment.text.split('\n');
        var legacyY = y;
        for (var i = 0; i < segLines.length; i++) {
          emit(
            segLines[i],
            xExpr: xExprFor(),
            yExpr: yExprFor(i, lines.length, legacyY),
            segStart: segment.start,
            segEnd: segment.end,
          );
          legacyY += lineHeight;
        }
      }
    } else {
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].isEmpty) {
          y += fontSize;
          continue;
        }
        emit(
          lines[i],
          xExpr: xExprFor(),
          yExpr: yExprFor(i, lines.length, y),
          segStart: exportStart,
          segEnd: exportEnd,
        );
        y += lineHeight;
      }
    }
    compositedClipIds.add(clip.id);
  }

  /// Shared raster-sticker compositing (SVG shape still / animated
  /// frame sequence): [stickerInputArgs] is the FFmpeg input for
  /// the transparent artwork; geometry, layer animation and motion
  /// attach are identical for both, matching the preview overlay.
  void compositeRasterSticker(
    core.Track track,
    core.Clip clip,
    List<String> stickerInputArgs,
  ) {
    inputArgs.addAll(stickerInputArgs);
    final inputIndex = inputCount++;
    var size = (_propNum(clip, 'stickerSizeFraction', 0.27) * height).round();
    if (size.isOdd) size += 1;
    size = size.clamp(2, math.max(2, height));
    final x = (_propNum(clip, 'textX', 0.35) * width).round();
    final y = (_propNum(clip, 'textY', 0.3) * height).round();
    final start = _seconds(exportTime(clip.start));
    final end = _seconds(exportTime(clip.end));
    final outLabel = 'vc${layer++}';
    if (_libraryFor(clip).isNotEmpty) {
      throw StateError(
        'Effect-library effects on sticker "${clip.label}" '
        'cannot apply to a raster sticker. Remove them in '
        'Effects before exporting.',
      );
    }
    final layerAnim = _layerAnimFor(clip);
    final attach = motionAttachForClip(clip);
    final attachExpr = attach == null
        ? null
        : motionAttachExpressions(attach, exportTimeOf: exportTime);
    if (!layerAnim.isActive && attach == null) {
      chains.add(
        '[$inputIndex:v]scale=$size:$size,format=rgba,'
        'setpts=PTS-STARTPTS+$start/TB'
        // Slice E: tpad transparent frames either side of the
        // clip range so framesync never queues the main stream
        // waiting for a late sticker (see overlay clip tpad).
        '${exportTime(clip.start) > Duration.zero ? ',setpts=PTS-$start/TB,tpad=start_mode=add:start_duration=$start:color=black@0' : ''}'
        '${totalExport > exportTime(clip.end) ? ',tpad=stop_mode=add:stop_duration=${_seconds(totalExport - exportTime(clip.end))}:color=black@0' : ''}'
        ',fps=${project.fps}[shape${clip.id.hashCode.abs()}]',
      );
      chains.add(
        '[$videoLabel][shape${clip.id.hashCode.abs()}]'
        "overlay=x=$x:y=$y:enable='between(t,$start,$end)'"
        ':eof_action=pass[$outLabel]',
      );
    } else {
      // Animated shape: scale/rotate/alpha expressions from
      // the same formulas the preview paints, on a fixed
      // transparent canvas (overlay resamples varying-size
      // foregrounds — same rule as overlay clips).
      final expr = layerAnimExpressions(
        layerAnim,
        exportTime(clip.end) - exportTime(clip.start),
        localVar: '(t-$start)',
      );
      var maxScale = 1.0;
      if (attach != null && attach.followScale) {
        for (final sample in attach.track.samples) {
          if (sample.scale > maxScale) maxScale = sample.scale;
        }
      }
      for (var i = 0; i <= 60; i++) {
        final t = Duration(
          microseconds: (clip.duration.inMicroseconds * i / 60).round(),
        );
        final scale = evaluateLayerAnimation(layerAnim, clip.duration, t).scale;
        if (scale > maxScale) maxScale = scale;
      }
      final attachRotates =
          attach != null && attach.followRotation && attach.hasRotation;
      final diag = (layerAnim.rotates || attachRotates) ? math.sqrt2 : 1.0;
      var canvas = (size * maxScale * diag).ceil();
      if (canvas.isOdd) canvas += 1;
      final filters = <String>[
        // Timestamp shift first: scale/geq expressions read
        // export time (t/T), like the overlay chain.
        'setpts=PTS-STARTPTS+$start/TB',
        "scale=w='max(2,trunc($size*(${expr.scale})${(attach?.followScale ?? false) ? '*(${attachExpr!.scale})' : ''}/2)*2)'"
            ":h='max(2,trunc($size*(${expr.scale})${(attach?.followScale ?? false) ? '*(${attachExpr!.scale})' : ''}/2)*2)':eval=frame",
        'format=rgba',
        'pad=$canvas:$canvas:(ow-iw)/2:(oh-ih)/2:color=black@0:eval=frame',
        if (layerAnim.rotates || attachRotates)
          "rotate='(${expr.rotationDeg})*${formatFilterNumber(math.pi / 180)}${attachRotates ? '+(${attachExpr!.rotationRad})' : ''}'"
              ':ow=$canvas:oh=$canvas:c=none',
        "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
            ":a='alpha(X,Y)*clip(${layerAnimExpressions(layerAnim, exportTime(clip.end) - exportTime(clip.start), localVar: '(T-$start)').opacity},0,1)'",
        // Slice E framesync tpad (see static sticker path).
        if (exportTime(clip.start) > Duration.zero) ...[
          'setpts=PTS-$start/TB',
          'tpad=start_mode=add:start_duration=$start:color=black@0',
        ],
        if (totalExport > exportTime(clip.end))
          'tpad=stop_mode=add'
              ':stop_duration=${_seconds(totalExport - exportTime(clip.end))}'
              ':color=black@0',
        'fps=${project.fps}',
      ];
      chains.add(
        '[$inputIndex:v]${filters.join(',')}'
        '[shape${clip.id.hashCode.abs()}]',
      );
      final inset = (canvas - size) / 2;
      chains.add(
        '[$videoLabel][shape${clip.id.hashCode.abs()}]'
        '${attach != null ? "overlay=x='(${attachExpr!.centreX})*$width-$canvas/2+(${expr.dx})*$width':y='(${attachExpr.centreY})*$height-$canvas/2+(${expr.dy})*$height'" : "overlay=x='${formatFilterNumber(x - inset)}+(${expr.dx})*$width':y='${formatFilterNumber(y - inset)}+(${expr.dy})*$height'"}'
        ":enable='between(t,$start,$end)':eof_action=pass[$outLabel]",
      );
    }
    videoLabel = outLabel;
    compositedClipIds.add(clip.id);
  }

  /// Own SVG shape sticker: the caller-rasterised transparent PNG
  /// as a looped still input, scaled to `stickerSizeFraction` of
  /// canvas height and overlaid at `textX`/`textY` for the clip's
  /// range — the same geometry the preview paints.
  void compositeShapeSticker(core.Track track, core.Clip clip) {
    final shapeId = clip.properties['stickerShapeId'];
    final pngPath = stickerPngPaths[clip.id];
    if (pngPath == null || !File(pngPath).existsSync()) {
      warnings.add(
        'Shape sticker "${clip.label}" ($shapeId) has no rasterised '
        'PNG; not composited into export.',
      );
      return;
    }
    compositeRasterSticker(track, clip, [
      '-loop',
      '1',
      '-t',
      _seconds(clip.duration),
      // CFR at project fps, like the text-overlay and canvas
      // loop inputs: without it image2 defaults to 25fps and
      // the tpad/fps chain must convert timestamps before
      // framesync can sync the late sticker (slice K2).
      '-framerate',
      '${project.fps}',
      '-i',
      pngPath,
    ]);
  }

  /// Own animated sticker: the caller-rasterised transparent PNG
  /// frame sequence (one frame per export frame, sampled with the
  /// same frame-at-time math the preview paints) as an image2
  /// input, composited exactly like a shape sticker. A missing
  /// sequence refuses the export instead of silently dropping the
  /// sticker or burning a static frame.
  void compositeAnimatedSticker(core.Track track, core.Clip clip) {
    final animId = clip.properties['stickerAnimId'];
    final sequence = animatedStickerSequences[clip.id];
    if (sequence == null) {
      throw StateError(
        'Animated sticker "${clip.label}" ($animId) has no '
        'rasterised frame sequence; export refused rather than '
        'dropping it or burning a static frame.',
      );
    }
    if (sequence.fps < 1 || sequence.frameCount < 1) {
      throw StateError(
        'Animated sticker "${clip.label}" ($animId) frame sequence '
        'is empty (${sequence.frameCount} frames at '
        '${sequence.fps}fps); export refused.',
      );
    }
    compositeRasterSticker(track, clip, [
      '-framerate',
      '${sequence.fps}',
      '-i',
      sequence.patternPath,
    ]);
  }

  /// Runs [body] (which composites [clip] onto [videoLabel])
  /// wrapped in the clip's strength envelope when animated
  /// (layer animation and/or effect-opacity keyframes):
  /// maskedmerge between the before frame and the effected
  /// frame at the combined opacity, gated to the clip range.
  /// No animation = body runs directly.
  void withStrengthEnvelope(core.Clip clip, void Function() body) {
    final anim = _layerAnimFor(clip);
    final opacityTrack =
        clip.keyframeTracks[core.KeyframeProperty.effectOpacity];
    final hasEffectOpacity = opacityTrack?.isNotEmpty ?? false;
    if (!anim.isActive && !hasEffectOpacity) {
      body();
      return;
    }
    final beforeLabel = 'envbefore$layer';
    final fxLabel = 'envfx$layer';
    chains.add('[$videoLabel]split=2[$beforeLabel][$fxLabel]');
    videoLabel = fxLabel;
    body();
    if (videoLabel == fxLabel) {
      // Body composited nothing (no-op layer): pass before.
      final outLabel = 'vc${layer++}';
      chains.add('[$beforeLabel]null[$outLabel]');
      videoLabel = outLabel;
      return;
    }
    final effectedLabel = videoLabel;
    final outLabel = 'vc${layer++}';
    final startSec = exportTime(clip.start).inMicroseconds / 1e6;
    final endSec = exportTime(clip.end).inMicroseconds / 1e6;
    final expr = layerAnimExpressions(
      anim,
      exportTime(clip.end) - exportTime(clip.start),
      localVar: '(T-${formatFilterNumber(startSec)})',
    );
    // Effect-opacity keyframes as a geq-T expression in
    // clip-local seconds (same track preview evaluates).
    final effectOpacityExpr = hasEffectOpacity
        ? motionTrackExpression(
            motion.KeyframeTrack([
              for (final key in opacityTrack!.keyframes)
                motion.Keyframe(
                  key.time.inMicroseconds / 1e6,
                  key.value,
                  interpolation: motionInterpolationFor(key.easingToNext),
                ),
            ]),
            clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
            timeVar: '(T-${formatFilterNumber(startSec)})',
          )
        : '1';
    chains.addAll(
      strengthEnvelopeChains(
        beforeLabel: beforeLabel,
        effectedLabel: effectedLabel,
        outputLabel: outLabel,
        scratchPrefix: 'env$layer',
        width: width,
        height: height,
        fps: project.fps,
        totalSeconds: totalExport.inMicroseconds / 1e6,
        kExpr:
            'between(T,${formatFilterNumber(startSec)},'
            '${formatFilterNumber(endSec)})*(${expr.opacity})'
            '*clip($effectOpacityExpr,0,1)',
      ),
    );
    videoLabel = outLabel;
  }

  void compositeAdjustment(core.Track track, core.Clip clip) {
    // Validated above (unreadable refuses before planning); a
    // no-op layer (disabled / transparent / identity) composites
    // nothing — identity already warned in validation.
    final settings = adjustmentLayerForClip(clip)!;
    if (settings.isNoOp) return;
    if (_hasPostEffects(clip)) {
      throw StateError(
        'Effect-library/plugin effects on adjustment layer '
        '"${clip.label}" cannot combine with its grade. Remove '
        'them in Effects before exporting.',
      );
    }
    withStrengthEnvelope(clip, () {
      final outLabel = 'vc${layer++}';
      chains.addAll(
        adjustmentExportChains(
          settings,
          inputLabel: videoLabel,
          outputLabel: outLabel,
          scratchPrefix: 'adj$layer',
          startSeconds: exportTime(clip.start).inMicroseconds / 1e6,
          endSeconds: exportTime(clip.end).inMicroseconds / 1e6,
        ),
      );
      videoLabel = outLabel;
    });
    compositedClipIds.add(clip.id);
  }

  void compositeEffect(core.Track track, core.Clip clip) {
    if (isAdjustmentClip(clip)) {
      compositeAdjustment(track, clip);
      return;
    }
    if (_hasPostEffects(clip)) {
      withStrengthEnvelope(clip, () {
        final outLabel = 'vc${layer++}';
        chains.addAll(
          _postEffectChains(
            clip,
            inputLabel: videoLabel,
            outputLabel: outLabel,
            scratchPrefix: 'rangelib$layer',
            width: width,
            height: height,
            enable:
                'between(t,${_seconds(exportTime(clip.start))},'
                '${_seconds(exportTime(clip.end))})',
          ),
        );
        videoLabel = outLabel;
      });
      compositedClipIds.add(clip.id);
      return;
    }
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
        ":enable='between(t,${_seconds(exportTime(clip.start))},${_seconds(exportTime(clip.end))})'";
    withStrengthEnvelope(clip, () {
      final outLabel = 'vc${layer++}';
      chains.add(
        '[$videoLabel]${filters.map((f) => '$f$enable').join(',')}[$outLabel]',
      );
      videoLabel = outLabel;
    });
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
          } else if (clip.properties['stickerAnimId'] is String) {
            compositeAnimatedSticker(track, clip);
          } else if (clip.properties['stickerShapeId'] is String) {
            compositeShapeSticker(track, clip);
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

  // Canvas frame border over the finished picture (the compiler
  // already drew it on the base graph; drawing the identical
  // solid drawbox again puts it over overlays/text too).
  final frameFilters = canvasFrameFilters(
    renderCanvasFor(project, width: width, height: height),
    RenderTarget(width, height),
  );
  if (frameFilters.isNotEmpty) {
    chains.add('[$videoLabel]${frameFilters.join(',')}[vframe]');
    videoLabel = 'vframe';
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
  // N4e ducking: duck-marked clips sidechain under the
  // non-ducking bus (voiceover / talking base). Base-track
  // ducking is bus-level: the strongest duck amount on an audible
  // base clip ducks the whole concatenated base bus.
  final baseDuckDb = baseMuted
      ? 0.0
      : baseClips.fold<double>(0, (m, c) => math.max(m, duckAmountDbOf(c)));
  final mixAll = <AudioMixSource>[
    AudioMixSource('abase', duckAmountDb: baseDuckDb),
    ...mixSources,
  ];
  final duckingSources = mixAll.where((s) => s.duckAmountDb > 0).length;
  final audibleTrigger =
      (baseDuckDb <= 0 && !baseMuted && baseClips.isNotEmpty) ||
      mixSources.any((s) => s.duckAmountDb <= 0);
  if (duckingSources > 0 && !audibleTrigger) {
    warnings.add(
      'Audio ducking is set but there is no other audible audio '
      '(voiceover or talking clip) to duck under; levels are '
      'unchanged in this export.',
    );
  }
  // Project loudness: measured gain on the final mix, the same
  // filter preview audio appends (preview = export). GIF sinks
  // audio anyway, so the gain chain only labels a real output.
  final projectLoudness = preset.container == ExportContainer.gif
      ? null
      : projectLoudnessFilter(project);
  chains.addAll(
    buildAudioMixChains(
      sources: mixAll,
      outputSuffix: projectLoudness == null ? audioSink : '[amixout]',
      prefix: 'mx',
      amixOptions: ':duration=first:dropout_transition=0',
    ),
  );
  if (projectLoudness != null) {
    chains.add('[amixout]$projectLoudness[afinal]');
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
    // Bound the output to the timeline duration. Without it a
    // filter branch whose timestamps run ahead (fps duplication
    // filling a gap, a stalled overlay/audio branch) queues
    // frames in memory without limit — observed as FFmpeg's
    // "1000 buffers queued in out_#0:0" then OOM (exit 143 /
    // runner lost communication in e2e_proof on CI, export
    // SIGKILL locally). The export is exactly totalExport long
    // by construction, so this truncates nothing legitimate.
    if (totalExport > Duration.zero) ...['-t', _seconds(totalExport)],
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
    duration: totalExport,
    warnings: warnings,
    graphHashes: graphHashes,
    compositedClipIds: compositedClipIds,
    textOverlaySegments: textOverlaySegments,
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

/// Cover/thumbnail preset for [canvas] at [tier] in [container]
/// (PNG/JPEG only): canvas-shaped like [presetForCanvas], nominal
/// H.264 codec (the png/mjpeg encoder actually runs).
ExportPreset coverPresetForCanvas(
  core.CanvasSettings canvas, {
  ResolutionTier tier = ResolutionTier.p1080,
  ExportContainer container = ExportContainer.png,
}) {
  if (!container.isImage) {
    throw ArgumentError.value(
      container,
      'container',
      'cover stills are PNG or JPEG',
    );
  }
  final shaped = presetForCanvas(canvas, tier: tier);
  return ExportPreset(
    id: 'cover-${tier.label}-${container.extension}',
    label:
        'Cover ${tier.label} ${shaped.width}x${shaped.height} '
        '${container.extension.toUpperCase()}',
    tier: tier,
    size: shaped.size,
    fps: shaped.fps,
    container: container,
    widthOverride: shaped.width,
    heightOverride: shaped.height,
  );
}

/// Plans a cover/thumbnail still at timeline instant [at] from the
/// EXACT export render graph: [planExport] composites base +
/// overlays + text/stickers + canvas at the cover size, then the
/// encoding tail is replaced with an accurate output-side seek to
/// [at] and a single PNG/JPEG frame. Preview = export = cover, by
/// construction — the cover is the frame the exported video shows
/// at that instant (transitions shrink export time the same way;
/// [at] is in export time, which equals timeline time when there
/// are no transitions).
///
/// Fail closed: [at] outside `[0, duration)` refuses instead of
/// silently clamping to a different frame than the user picked,
/// and an empty/missing-media timeline refuses via [planExport].
ExportPlan planCoverExport({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required ExportPreset preset,
  required String tempOutputPath,
  required Duration at,
  Map<String, String> bundledFontPaths = const {},
  Map<String, String> stickerPngPaths = const {},
  Map<String, AnimatedStickerSequenceInput> animatedStickerSequences = const {},

  /// Base clips whose beauty was pre-rendered on-device into an
  /// intermediate source (slice 18, beauty_export_prerender.dart).
  /// Those clips do not get the saved-not-applied warning.
  Set<String> beautyPrerenderedClipIds = const {},
  Set<String> segmentationPrerenderedClipIds = const {},
  TextBurnInMode textBurnInMode = TextBurnInMode.drawtext,
  String? textOverlayDir,
}) {
  if (!preset.isImage) {
    throw ArgumentError.value(
      preset.container,
      'preset.container',
      'cover export needs a PNG/JPEG preset',
    );
  }
  // Plan with the nominal H.264 video preset at the same size so
  // the graph (canvas stage, overlays, drawtext) is identical to
  // the video export's; only the tail changes.
  final videoPreset = ExportPreset(
    id: '${preset.id}-graph',
    label: preset.label,
    tier: preset.tier,
    size: preset.size,
    fps: preset.fps,
    widthOverride: preset.width,
    heightOverride: preset.height,
  );
  final plan = planExport(
    project: project,
    bin: bin,
    preset: videoPreset,
    tempOutputPath: tempOutputPath,
    bundledFontPaths: bundledFontPaths,
    stickerPngPaths: stickerPngPaths,
    animatedStickerSequences: animatedStickerSequences,
    beautyPrerenderedClipIds: beautyPrerenderedClipIds,
    segmentationPrerenderedClipIds: segmentationPrerenderedClipIds,
    textBurnInMode: textBurnInMode,
    textOverlayDir: textOverlayDir,
  );
  if (at.isNegative || at >= plan.duration) {
    throw StateError(
      'Cover time ${at.inMilliseconds / 1000}s is outside the '
      'timeline (0–${plan.duration.inMilliseconds / 1000}s). '
      'Pick a frame inside the video.',
    );
  }
  final mapIndex = plan.args.indexOf('[vfinal]') - 1;
  if (mapIndex < 0 || plan.args[mapIndex] != '-map') {
    throw StateError('Export graph has no video output to take a cover from.');
  }
  final seconds = at.inMicroseconds / 1e6;
  // The video plan's [afinal] audio output is unmapped in a
  // still; sink it in-graph (anullsink is in the pinned LGPL
  // filter allowlist, same as the GIF path) or FFmpeg refuses
  // the unconnected filter output.
  final head = plan.args.sublist(0, mapIndex);
  final fcIndex = head.indexOf('-filter_complex');
  if (fcIndex >= 0 && head[fcIndex + 1].contains('[afinal]')) {
    head[fcIndex + 1] = '${head[fcIndex + 1]};[afinal]anullsink';
  }
  return ExportPlan(
    textOverlaySegments: plan.textOverlaySegments,
    args: [
      ...head,
      '-map',
      '[vfinal]',
      // Output-side seek: decodes from the start and lands on the
      // exact frame (accurate, unlike input-side keyframe seek).
      '-ss',
      seconds.toStringAsFixed(3),
      ...const FfmpegArgsBuilder().encodingArgs(
        preset: preset,
        outputPath: tempOutputPath,
        fitToFrame: false,
      ),
    ],
    duration: plan.duration,
    warnings: plan.warnings,
    graphHashes: plan.graphHashes,
    compositedClipIds: plan.compositedClipIds,
  );
}
