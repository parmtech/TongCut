/// Video / body / photo effect libraries (own presets,
/// preview = export).
///
/// A browsable catalogue of own effect presets in three
/// categories. A clip carries a stack of applied effects in
/// the JSON-safe [libraryEffectsProperty] (`[{id, strength}]`,
/// strength 0..1, applied in order, undoable via the
/// controller). The same stack can ride:
///
/// - a base video/photo clip (export post chain; preview
///   carries point/single-spatial stacks live in the shader,
///   slice H, temporal/oversized stacks route to the
///   labelled FFmpeg graph still compiling the identical
///   fragment),
/// - an overlay / sticker-media clip (export fragment;
///   preview outline labels it export-applied, like blend/PiP),
/// - a timed effect-range clip (whole frame for its range;
///   shader whole-frame pass when carried, else graph still
///   at the playhead).
///
/// Body effects are classic-CV outline/glow/trail/motion looks
/// built from edge detection, frame differencing (tblend),
/// temporal mixing and centre-weighted radial masks
/// (geq + maskedmerge), plus slice-I cutout looks driven by
/// classic on-device segmentation (tongcut_beauty
/// segmentBodyClassicCv: background-model/motion/colour,
/// NO segmentation model — AI is skipped). Motion looks
/// light up whatever moves (a moving background moves too)
/// and the backdrop/colour-centre looks assume the subject
/// is near the centre; cutouts are an approximation that
/// renders in export pre-render on the base clip (preview
/// labels them export-applied, never a fake still). The
/// sheet labels all of this honestly.
///
/// Every preset compiles to LGPL core FFmpeg filters only
/// (never GPL eq/boxblur/hqdn3d); the filters used are in the
/// pinned build allowlist (native/ffmpeg/scripts/common.sh).
/// Strength is parametric where the filter allows, otherwise a
/// split/blend mix at the strength opacity. Unreadable stored
/// data / unknown ids throw [FormatException] naming the clip
/// — export refuses instead of silently dropping an effect.
library;

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart'
    show
        LibraryPreviewOp,
        LibraryPreviewOpKind,
        formatFilterNumber,
        libraryStackUnsupportedReason;

/// Clip property holding the applied effect stack JSON list.
const String libraryEffectsProperty = 'libraryEffects';

enum EffectCategory { video, body, photo }

/// One own effect preset in the library.
class LibraryEffectPreset {
  const LibraryEffectPreset({
    required this.id,
    required this.label,
    required this.category,
    required this.description,
    this.temporal = false,
    this.segmentationPrerender = false,
  });

  final String id;
  final String label;
  final EffectCategory category;
  final String description;

  /// True when the look mixes frames over time (trail/echo/
  /// scroll): a single preview still shows its first-frame
  /// state, labelled in the sheet.
  final bool temporal;

  /// True for slice-I cutout looks: no FFmpeg fragment can
  /// segment, so these render frame-by-frame in export
  /// pre-render (body_cutout_prerender.dart) on the base
  /// clip only. [libraryEffectChains] refuses them; the
  /// planner strips them only for pre-rendered clips and
  /// refuses otherwise (never silently dropped).
  final bool segmentationPrerender;
}

/// The own catalogue. Ids are stable (stored in projects).
const List<LibraryEffectPreset> effectLibrary = [
  // --- Video -------------------------------------------------
  LibraryEffectPreset(
    id: 'video-rgb-split',
    label: 'RGB split',
    category: EffectCategory.video,
    description: 'Red/blue channel shift fringing.',
  ),
  LibraryEffectPreset(
    id: 'video-glitch',
    label: 'Glitch grain',
    category: EffectCategory.video,
    description: 'Channel shift plus temporal grain.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'video-pixelate',
    label: 'Pixelate',
    category: EffectCategory.video,
    description: 'Block mosaic.',
  ),
  LibraryEffectPreset(
    id: 'video-sketch',
    label: 'Sketch',
    category: EffectCategory.video,
    description: 'Edge-detect pencil lines on white.',
  ),
  LibraryEffectPreset(
    id: 'video-neon-edges',
    label: 'Neon edges',
    category: EffectCategory.video,
    description: 'Glowing colour edges on black.',
  ),
  LibraryEffectPreset(
    id: 'video-posterize',
    label: 'Posterize',
    category: EffectCategory.video,
    description: 'Stepped colour bands.',
  ),
  LibraryEffectPreset(
    id: 'video-invert',
    label: 'Invert',
    category: EffectCategory.video,
    description: 'Negative image.',
  ),
  LibraryEffectPreset(
    id: 'video-thermal',
    label: 'Thermal',
    category: EffectCategory.video,
    description: 'False-colour heat palette.',
  ),
  LibraryEffectPreset(
    id: 'video-trail',
    label: 'Light trail',
    category: EffectCategory.video,
    description: 'Decaying frame trail behind motion.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'video-echo',
    label: 'Echo mix',
    category: EffectCategory.video,
    description: 'Successive frames mixed together.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'video-drift-scroll',
    label: 'Drift scroll',
    category: EffectCategory.video,
    description: 'Slow continuous frame scroll.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'video-pulse-vignette',
    label: 'Pulse vignette',
    category: EffectCategory.video,
    description: 'Breathing darkened corners.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'video-sharpen-pop',
    label: 'Sharpen pop',
    category: EffectCategory.video,
    description: 'Strong unsharp detail.',
  ),
  LibraryEffectPreset(
    id: 'video-dream',
    label: 'Dream glow',
    category: EffectCategory.video,
    description: 'Blurred screen-blend glow.',
  ),
  // --- Body (classic CV, no segmentation model) --------------
  LibraryEffectPreset(
    id: 'body-outline-glow',
    label: 'Outline glow',
    category: EffectCategory.body,
    description: 'Subject edges glow over the frame.',
  ),
  LibraryEffectPreset(
    id: 'body-neon-outline',
    label: 'Neon outline',
    category: EffectCategory.body,
    description: 'Matte-lemon neon edge outline.',
  ),
  LibraryEffectPreset(
    id: 'body-aura',
    label: 'Aura halo',
    category: EffectCategory.body,
    description: 'Soft light halo around the subject.',
  ),
  LibraryEffectPreset(
    id: 'body-silhouette',
    label: 'Silhouette',
    category: EffectCategory.body,
    description: 'Two-tone carbon/lemon silhouette.',
  ),
  LibraryEffectPreset(
    id: 'body-shadow-trail',
    label: 'Shadow trail',
    category: EffectCategory.body,
    description: 'Long decaying motion shadow.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'body-echo-ghost',
    label: 'Echo ghost',
    category: EffectCategory.body,
    description: 'Ghost copies trailing the movement.',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'body-edge-pop',
    label: 'Edge pop',
    category: EffectCategory.body,
    description: 'Sharpened edges lifted from background.',
  ),
  LibraryEffectPreset(
    id: 'body-spotlight',
    label: 'Spotlight',
    category: EffectCategory.body,
    description: 'Mono frame, lit centre, dark corners.',
  ),
  // Slice G: segmentation-free classic-CV depth (motion
  // differencing + centre-weighted masks), labelled as such.
  LibraryEffectPreset(
    id: 'body-motion-glow',
    label: 'Motion glow',
    category: EffectCategory.body,
    description: 'Moving edges glow (frame difference, not a body mask).',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'body-motion-silhouette',
    label: 'Motion silhouette',
    category: EffectCategory.body,
    description:
        'Whatever moves turns lemon on carbon (motion, not a '
        'body mask).',
    temporal: true,
  ),
  LibraryEffectPreset(
    id: 'body-rim-light',
    label: 'Rim light',
    category: EffectCategory.body,
    description: 'Warm light traced along subject edges.',
  ),
  LibraryEffectPreset(
    id: 'body-contour-lines',
    label: 'Contour lines',
    category: EffectCategory.body,
    description: 'Hard contour lines over the frame.',
  ),
  LibraryEffectPreset(
    id: 'body-backdrop-blur',
    label: 'Backdrop blur',
    category: EffectCategory.body,
    description:
        'Centre stays sharp, edges blur (centre-weighted, not '
        'segmentation — keep the subject centred).',
  ),
  LibraryEffectPreset(
    id: 'body-colour-centre',
    label: 'Colour centre',
    category: EffectCategory.body,
    description:
        'Colour centre, mono surround (centre-weighted, not '
        'segmentation).',
  ),
  LibraryEffectPreset(
    id: 'body-chroma-pop',
    label: 'Chroma pop',
    category: EffectCategory.body,
    description: 'Saturation and edge pop for the subject.',
  ),
  LibraryEffectPreset(
    id: 'body-strobe-trail',
    label: 'Strobe trail',
    category: EffectCategory.body,
    description: 'Banded colour trail behind movement.',
    temporal: true,
  ),
  // Slice I cutouts: classic-CV segmentation mask (no
  // model), rendered in export pre-render; approximation
  // labelled in the sheet + descriptions.
  LibraryEffectPreset(
    id: 'body-cutout-blur',
    label: 'Cutout backdrop blur',
    category: EffectCategory.body,
    description:
        'Segmented subject stays sharp, background blurs '
        '(classic segmentation, no model; export pre-render '
        'on the base clip, preview labels it export-applied).',
    segmentationPrerender: true,
  ),
  LibraryEffectPreset(
    id: 'body-cutout-colour',
    label: 'Cutout colour pop',
    category: EffectCategory.body,
    description:
        'Segmented subject in colour, background mono '
        '(classic segmentation, no model; export pre-render '
        'on the base clip, preview labels it export-applied).',
    segmentationPrerender: true,
  ),
  LibraryEffectPreset(
    id: 'body-cutout-silhouette',
    label: 'Cutout silhouette',
    category: EffectCategory.body,
    description:
        'Segmented subject matte-lemon on carbon (classic '
        'segmentation, no model; export pre-render on the '
        'base clip, preview labels it export-applied).',
    segmentationPrerender: true,
  ),
  // --- Photo ---------------------------------------------------
  LibraryEffectPreset(
    id: 'photo-faded-film',
    label: 'Faded film',
    category: EffectCategory.photo,
    description: 'Lifted blacks, warm fade, fine grain.',
  ),
  LibraryEffectPreset(
    id: 'photo-sepia',
    label: 'Sepia print',
    category: EffectCategory.photo,
    description: 'Classic sepia matrix.',
  ),
  LibraryEffectPreset(
    id: 'photo-duotone',
    label: 'Lemon duotone',
    category: EffectCategory.photo,
    description: 'Carbon shadows to matte-lemon highlights.',
  ),
  LibraryEffectPreset(
    id: 'photo-instant',
    label: 'Instant frame',
    category: EffectCategory.photo,
    description: 'White instant-print border.',
  ),
  LibraryEffectPreset(
    id: 'photo-halftone',
    label: 'Halftone dots',
    category: EffectCategory.photo,
    description: 'Newsprint dot-screen approximation.',
  ),
  LibraryEffectPreset(
    id: 'photo-cross',
    label: 'Cross process',
    category: EffectCategory.photo,
    description: 'Shifted channel curves.',
  ),
  LibraryEffectPreset(
    id: 'photo-soft-glow',
    label: 'Soft glow',
    category: EffectCategory.photo,
    description: 'Portrait soft-focus glow.',
  ),
  LibraryEffectPreset(
    id: 'photo-bw-contrast',
    label: 'B&W contrast',
    category: EffectCategory.photo,
    description: 'High-contrast monochrome.',
  ),
];

LibraryEffectPreset? libraryEffectById(String id) {
  for (final preset in effectLibrary) {
    if (preset.id == id) return preset;
  }
  return null;
}

List<LibraryEffectPreset> libraryEffectsIn(EffectCategory category) => [
  for (final preset in effectLibrary)
    if (preset.category == category) preset,
];

/// One applied effect on a clip.
class AppliedLibraryEffect {
  const AppliedLibraryEffect({required this.id, this.strength = 0.7});

  final String id;

  /// 0..1.
  final double strength;

  LibraryEffectPreset get preset => libraryEffectById(id)!;

  AppliedLibraryEffect copyWith({double? strength}) => AppliedLibraryEffect(
    id: id,
    strength: (strength ?? this.strength).clamp(0.0, 1.0).toDouble(),
  );

  Map<String, Object?> toJson() => {'id': id, 'strength': strength};

  @override
  bool operator ==(Object other) =>
      other is AppliedLibraryEffect &&
      other.id == id &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(id, strength);
}

/// Effect stack stored on [clip] (empty when absent). Throws
/// [FormatException] naming the clip on unreadable data or an
/// unknown preset id.
List<AppliedLibraryEffect> libraryEffectsForClip(core.Clip clip) {
  final raw = clip.properties[libraryEffectsProperty];
  if (raw == null) return const [];
  if (raw is! List) {
    throw FormatException(
      'Clip "${clip.label}" has unreadable effect library data; '
      'fix or remove its effects before exporting.',
    );
  }
  final result = <AppliedLibraryEffect>[];
  for (final entry in raw) {
    if (entry is! Map) {
      throw FormatException(
        'Clip "${clip.label}" has unreadable effect library data; '
        'fix or remove its effects before exporting.',
      );
    }
    final id = entry['id'];
    final strength = entry['strength'];
    if (id is! String || libraryEffectById(id) == null) {
      throw FormatException(
        'Clip "${clip.label}" uses unknown library effect "$id"; '
        'remove it before exporting.',
      );
    }
    if (strength != null &&
        (strength is! num || strength < 0 || strength > 1)) {
      throw FormatException(
        'Clip "${clip.label}" effect "$id" strength must be 0..1.',
      );
    }
    result.add(
      AppliedLibraryEffect(
        id: id,
        strength: (strength as num?)?.toDouble() ?? 0.7,
      ),
    );
  }
  return result;
}

/// Fail-soft variant for preview/UI.
List<AppliedLibraryEffect> libraryEffectsForClipOrEmpty(core.Clip? clip) {
  if (clip == null) return const [];
  try {
    return libraryEffectsForClip(clip);
  } on FormatException {
    return const [];
  }
}

/// Property map storing [stack] (null clears when empty).
Map<String, Object?> libraryEffectsProperties(
  List<AppliedLibraryEffect> stack,
) => {
  libraryEffectsProperty: stack.isEmpty
      ? null
      : [for (final e in stack) e.toJson()],
};

/// Short labels for preview layers, e.g. `fx:RGB split+Trail`.
/// Cutout presets carry an `[export-prerender]` marker: the
/// preview still does not show them (labelled, not faked).
String describeLibraryEffects(List<AppliedLibraryEffect> stack) => stack.isEmpty
    ? ''
    : 'fx:${stack.map((e) => e.preset.segmentationPrerender ? '${e.preset.label}[export-prerender]' : e.preset.label).join('+')}';

/// True when [id] is a segmentation cutout preset.
bool isSegmentationPrerenderEffect(String id) =>
    libraryEffectById(id)?.segmentationPrerender ?? false;

/// Cutout effects in [stack], in stack order.
List<AppliedLibraryEffect> segmentationEffectsIn(
  List<AppliedLibraryEffect> stack,
) => [
  for (final e in stack)
    if (e.preset.segmentationPrerender) e,
];

/// Slice H shader-preview mapping: preset id -> shader op.
/// Temporal presets (trail/echo/scroll/motion/pulse/strobe/
/// glitch) are absent on purpose: a stack containing one
/// previews as the labelled FFmpeg graph still (first-frame
/// state), never a faked still-frame approximation.
const Map<String, LibraryPreviewOpKind> _libraryPreviewKinds = {
  'video-rgb-split': LibraryPreviewOpKind.rgbSplit,
  'video-pixelate': LibraryPreviewOpKind.pixelate,
  'video-sketch': LibraryPreviewOpKind.sketch,
  'video-neon-edges': LibraryPreviewOpKind.neonEdges,
  'video-posterize': LibraryPreviewOpKind.posterize,
  'video-invert': LibraryPreviewOpKind.invert,
  'video-thermal': LibraryPreviewOpKind.thermal,
  'video-sharpen-pop': LibraryPreviewOpKind.sharpenPop,
  'video-dream': LibraryPreviewOpKind.dreamGlow,
  'body-outline-glow': LibraryPreviewOpKind.outlineGlow,
  'body-neon-outline': LibraryPreviewOpKind.neonOutline,
  'body-aura': LibraryPreviewOpKind.aura,
  'body-silhouette': LibraryPreviewOpKind.silhouette,
  'body-edge-pop': LibraryPreviewOpKind.edgePop,
  'body-spotlight': LibraryPreviewOpKind.spotlight,
  'body-rim-light': LibraryPreviewOpKind.rimLight,
  'body-contour-lines': LibraryPreviewOpKind.contourLines,
  'body-backdrop-blur': LibraryPreviewOpKind.backdropBlur,
  'body-colour-centre': LibraryPreviewOpKind.colourCentre,
  'body-chroma-pop': LibraryPreviewOpKind.chromaPop,
  'photo-faded-film': LibraryPreviewOpKind.fadedFilm,
  'photo-sepia': LibraryPreviewOpKind.sepia,
  'photo-duotone': LibraryPreviewOpKind.duotone,
  'photo-instant': LibraryPreviewOpKind.instantFrame,
  'photo-halftone': LibraryPreviewOpKind.halftone,
  'photo-cross': LibraryPreviewOpKind.crossProcess,
  'photo-soft-glow': LibraryPreviewOpKind.dreamGlow,
  'photo-bw-contrast': LibraryPreviewOpKind.bwContrast,
};

/// True when [preset] previews live in the shader (slice H).
bool libraryPresetShaderCarried(LibraryEffectPreset preset) =>
    _libraryPreviewKinds.containsKey(preset.id);

/// Shader ops for [stack], or null when the stack must route
/// to the labelled FFmpeg graph still (temporal preset,
/// over capacity, or more than one spatial op). [aspect] is
/// the canvas width/height for radial/border ops.
List<LibraryPreviewOp>? libraryPreviewOpsForStack(
  List<AppliedLibraryEffect> stack, {
  double aspect = 16 / 9,
}) {
  final ops = <LibraryPreviewOp>[];
  for (final effect in stack) {
    final kind = _libraryPreviewKinds[effect.id];
    if (kind == null) return null;
    ops.add(
      LibraryPreviewOp(
        kind,
        effect.strength,
        param: effect.id == 'photo-soft-glow'
            ? 1
            : (kind == LibraryPreviewOpKind.spotlight ||
                      kind == LibraryPreviewOpKind.instantFrame
                  ? aspect
                  : 0),
      ),
    );
  }
  if (libraryStackUnsupportedReason(ops) != null) return null;
  return ops;
}

String _n(double v) => formatFilterNumber(v);

/// Linear filter list for one preset at [strength], or null
/// when the preset needs a split/blend fragment (see
/// [_fragmentChains]). [width]/[height] are the stream size
/// (instant frame border maths).
List<String>? _linearFilters(
  String id,
  double s,
  int width,
  int height,
) => switch (id) {
  'video-rgb-split' => [
    'rgbashift=rh=${(14 * s).round()}:bh=${(-14 * s).round()}',
  ],
  'video-glitch' => [
    'rgbashift=rh=${(10 * s).round()}:bh=${(-10 * s).round()}'
        ':rv=${(4 * s).round()}',
    'noise=c0s=${(6 + 30 * s).round()}:c0f=t+u:c1s=${(6 + 30 * s).round()}:c1f=t+u:c2s=${(6 + 30 * s).round()}:c2f=t+u',
  ],
  'video-pixelate' => [
    'pixelize=w=${(2 + 30 * s).round()}:h=${(2 + 30 * s).round()}:planes=7',
  ],
  'video-sketch' => [
    'format=gray',
    'edgedetect=low=${_n(0.12 - 0.08 * s)}:high=${_n(0.35 - 0.2 * s)}',
    'format=yuv420p',
    // lutrgb negval, not negate (GPL filter, absent from the
    // LGPL-clean pinned build).
    'lutrgb=r=negval:g=negval:b=negval',
  ],
  'video-neon-edges' => [
    'edgedetect=mode=colormix:low=${_n(0.1 - 0.06 * s)}'
        ':high=${_n(0.3 - 0.18 * s)}',
    'gblur=sigma=${_n(0.6 + 1.4 * s)}',
    'colorchannelmixer=rr=${_n(1 + 0.6 * s)}:gg=${_n(1 + 0.4 * s)}'
        ':bb=${_n(1 + 0.8 * s)}',
  ],
  'video-posterize' => [
    // Steps shrink with strength: 16 bands at 0, 3 at 1.
    "lutrgb=r='floor(val/${(64 * s + 8).round()})*${(64 * s + 8).round()}'"
        ":g='floor(val/${(64 * s + 8).round()})*${(64 * s + 8).round()}'"
        ":b='floor(val/${(64 * s + 8).round()})*${(64 * s + 8).round()}'",
  ],
  'video-trail' => ['lagfun=decay=${_n(0.55 + 0.42 * s)}:planes=7'],
  'video-echo' => [
    'tmix=frames=${2 + (6 * s).round()}:weights=${[for (var i = 0; i < 2 + (6 * s).round(); i++) _n(1 - i * 0.08)].join(' ')}:planes=7',
  ],
  'video-drift-scroll' => ['scroll=h=${_n(0.004 + 0.03 * s)}'],
  'video-pulse-vignette' => [
    "vignette=angle='PI/${_n(6 - 2.5 * s)}+${_n(0.05 + 0.1 * s)}"
        "*sin(2*PI*t)':eval=frame",
  ],
  'video-sharpen-pop' => [
    'unsharp=lx=5:ly=5:la=${_n(0.4 + 1.6 * s)}:cx=3:cy=3:ca=${_n(0.3 * s)}',
  ],
  'body-shadow-trail' => [
    'lagfun=decay=${_n(0.7 + 0.28 * s)}:planes=7',
    'colorchannelmixer=rr=${_n(1 - 0.25 * s)}:gg=${_n(1 - 0.25 * s)}'
        ':bb=${_n(1 - 0.2 * s)}',
  ],
  'body-echo-ghost' => [
    'tmix=frames=${3 + (7 * s).round()}:weights=${[for (var i = 0; i < 3 + (7 * s).round(); i++) _n(1 - i * 0.09)].join(' ')}:planes=7',
    'unsharp=lx=3:ly=3:la=${_n(0.5 * s)}',
  ],
  'body-spotlight' => [
    'hue=s=${_n(1 - 0.85 * s)}',
    'curves=all=\'0/0 0.5/${_n(0.5 + 0.06 * s)} 1/1\'',
    "vignette=angle='PI/${_n(7 - 3.5 * s)}'",
  ],
  'body-chroma-pop' => [
    'hue=s=${_n(1 + 0.6 * s)}',
    'curves=all=\'0/0 0.25/${_n(0.25 - 0.05 * s)} '
        '0.75/${_n(0.75 + 0.05 * s)} 1/1\'',
    'unsharp=lx=3:ly=3:la=${_n(0.7 * s)}',
  ],
  'body-strobe-trail' => [
    'lagfun=decay=${_n(0.6 + 0.35 * s)}:planes=7',
    // Posterised bands shrink as strength rises.
    "lutrgb=r='floor(val/${(64 - 36 * s).round()})*${(64 - 36 * s).round()}'"
        ":g='floor(val/${(64 - 36 * s).round()})*${(64 - 36 * s).round()}'"
        ":b='floor(val/${(64 - 36 * s).round()})*${(64 - 36 * s).round()}'",
    'hue=h=${_n(24 * s)}',
  ],
  'photo-faded-film' => [
    'curves=all=\'0/${_n(0.16 * s)} 0.5/${_n(0.5 + 0.04 * s)} '
        '1/${_n(1 - 0.08 * s)}\'',
    'colorbalance=rs=${_n(0.08 * s)}:gs=${_n(0.03 * s)}'
        ':bs=${_n(-0.08 * s)}:rh=${_n(0.05 * s)}:bh=${_n(-0.05 * s)}',
    'noise=c0s=${(4 + 14 * s).round()}:c0f=u:c1s=${(4 + 14 * s).round()}:c1f=u:c2s=${(4 + 14 * s).round()}:c2f=u',
  ],
  'photo-sepia' => [
    // Identity -> sepia matrix interpolated by strength.
    'colorchannelmixer='
        'rr=${_n(1 - 0.607 * s)}:rg=${_n(0.769 * s)}:rb=${_n(0.189 * s)}'
        ':gr=${_n(0.349 * s)}:gg=${_n(1 - 0.314 * s)}:gb=${_n(0.168 * s)}'
        ':br=${_n(0.272 * s)}:bg=${_n(0.534 * s)}:bb=${_n(1 - 0.869 * s)}',
  ],
  'photo-instant' => [
    // White border (thicker bottom), scaled back to stream size.
    'pad=${width + (width * 0.12 * s).round()}'
        ':${height + (height * 0.22 * s).round()}'
        ':${(width * 0.06 * s).round()}:${(height * 0.05 * s).round()}'
        ':color=white',
    'scale=$width:$height',
  ],
  'photo-halftone' => [
    'format=gray',
    'pixelize=w=${(3 + 9 * s).round()}:h=${(3 + 9 * s).round()}:planes=7',
    'curves=all=\'0/0 0.45/${_n(0.45 - 0.2 * s)} '
        '0.55/${_n(0.55 + 0.2 * s)} 1/1\'',
    'format=yuv420p',
  ],
  'photo-cross' => [
    'curves=r=\'0/${_n(0.08 * s)} 0.5/0.55 1/${_n(1 - 0.05 * s)}\''
        ':g=\'0/0 0.5/${_n(0.5 - 0.05 * s)} 1/1\''
        ':b=\'0/${_n(0.12 * s)} 0.5/${_n(0.5 + 0.06 * s)} 1/${_n(1 - 0.1 * s)}\'',
  ],
  'photo-bw-contrast' => [
    'hue=s=${_n(1 - s)}',
    'curves=all=\'0/0 0.25/${_n(0.25 - 0.09 * s)} '
        '0.75/${_n(0.75 + 0.09 * s)} 1/1\'',
  ],
  _ => null,
};

/// Split/blend fragment for presets that mix a processed copy
/// over the original. Returns chains from [input] to [output];
/// [enable] (timeline expression, no quotes) gates the final
/// blend for effect-range clips (blend passes its top input —
/// the original — through while disabled).
List<String> _fragmentChains(
  String id,
  double s,
  String input,
  String output,
  String scratch, {
  String? enable,
}) {
  final orig = '${scratch}orig';
  final fxIn = '${scratch}fxin';
  final fxOut = '${scratch}fxout';
  final enableArg = enable == null ? '' : ":enable='$enable'";
  // Slice G centre-weighted masks (geq radial ellipse +
  // maskedmerge): NOT segmentation — the sharp/colour region
  // is a fixed centre ellipse, labelled in the sheet. The
  // final blend carries strength + the range enable gate
  // (maskedmerge itself is not timeline-gated here), exactly
  // like the split/blend fragments below: original on top,
  // all_opacity is the original's share.
  if (id == 'body-backdrop-blur' || id == 'body-colour-centre') {
    final centre = '${scratch}centre';
    final surroundIn = '${scratch}surrin';
    final surround = '${scratch}surr';
    final maskIn = '${scratch}maskin';
    final mask = '${scratch}mask';
    final merged = '${scratch}merged';
    final rx = id == 'body-backdrop-blur' ? 0.42 : 0.40;
    final ry = id == 'body-backdrop-blur' ? 0.46 : 0.44;
    final surroundFilters = id == 'body-backdrop-blur'
        ? 'gblur=sigma=${_n(4 + 16 * s)}'
        : 'hue=s=${_n(1 - 0.92 * s)}';
    final opacity = 0.35 + 0.65 * s;
    return [
      '[$input]split=4[$orig][$centre][$surroundIn][$maskIn]',
      '[$surroundIn]$surroundFilters[$surround]',
      '[$maskIn]format=gray,'
          "geq=lum='255*clip(1.6-2.2*sqrt(pow((X/W-0.5)/$rx,2)"
          "+pow((Y/H-0.52)/$ry,2)),0,1)'[$mask]",
      // maskedmerge: mask white takes the second input
      // (centre), black takes the first (surround).
      '[$surround][$centre][$mask]maskedmerge[$merged]',
      '[$orig][$merged]blend=all_mode=normal'
          ':all_opacity=${_n((1 - opacity).clamp(0, 1).toDouble())}'
          '$enableArg[$output]',
    ];
  }
  // (processed-branch filters, blend mode, blend opacity).
  final (List<String> branch, String mode, double opacity) = switch (id) {
    'video-invert' => (['lutrgb=r=negval:g=negval:b=negval'], 'normal', s),
    'video-thermal' => (['pseudocolor=preset=turbo'], 'normal', s),
    'video-dream' => (
      ['gblur=sigma=${_n(4 + 16 * s)}'],
      'screen',
      0.25 + 0.55 * s,
    ),
    'body-outline-glow' => (
      [
        'edgedetect=low=${_n(0.1 - 0.06 * s)}:high=${_n(0.3 - 0.18 * s)}',
        'gblur=sigma=${_n(1 + 3 * s)}',
        'colorchannelmixer=rr=${_n(1 + 0.8 * s)}:gg=${_n(1 + 0.8 * s)}'
            ':bb=${_n(1 + 0.8 * s)}',
      ],
      'screen',
      0.35 + 0.6 * s,
    ),
    'body-neon-outline' => (
      [
        'format=gray',
        'edgedetect=low=${_n(0.1 - 0.06 * s)}:high=${_n(0.3 - 0.18 * s)}',
        // Colourise edges matte lemon (232,226,119).
        "lutrgb=r='val*0.91':g='val*0.89':b='val*0.47'",
        'gblur=sigma=${_n(0.8 + 2 * s)}',
        'format=yuv420p',
      ],
      'screen',
      0.4 + 0.6 * s,
    ),
    'body-aura' => (
      ['gblur=sigma=${_n(8 + 30 * s)}', 'hue=s=${_n(1 + 0.5 * s)}'],
      'screen',
      0.2 + 0.5 * s,
    ),
    'body-silhouette' => (
      [
        'format=gray',
        // Threshold to carbon (24,24,28) / lemon (232,226,119).
        "lutrgb=r='if(gt(val,${(150 - 60 * s).round()}),232,24)'"
            ":g='if(gt(val,${(150 - 60 * s).round()}),226,24)'"
            ":b='if(gt(val,${(150 - 60 * s).round()}),119,28)'",
        'format=yuv420p',
      ],
      'normal',
      0.35 + 0.65 * s,
    ),
    'body-edge-pop' => (
      [
        'edgedetect=mode=colormix:low=${_n(0.12 - 0.07 * s)}'
            ':high=${_n(0.35 - 0.2 * s)}',
        'unsharp=lx=3:ly=3:la=${_n(0.6 + s)}',
      ],
      'screen',
      0.25 + 0.55 * s,
    ),
    // Slice G motion differencing: tblend difference lights
    // whatever changed since the previous frame. Static
    // background stays dark; a panning camera lights the
    // whole frame — labelled motion, never a body mask.
    'body-motion-glow' => (
      [
        'tblend=all_mode=difference',
        "lutrgb=r='min(val*${_n(1.5 + 2.5 * s)},255)'"
            ":g='min(val*${_n(1.5 + 2.5 * s)},255)'"
            ":b='min(val*${_n(1 + 1.5 * s)},255)'",
        'gblur=sigma=${_n(0.8 + 2.2 * s)}',
      ],
      'screen',
      0.35 + 0.6 * s,
    ),
    'body-motion-silhouette' => (
      [
        'tblend=all_mode=difference',
        'format=gray',
        // Threshold falls as strength rises: subtler motion
        // joins the silhouette. Lemon (232,226,119) on
        // carbon (24,24,28), same palette as body-silhouette.
        "lutrgb=r='if(gt(val,${(42 - 30 * s).round()}),232,24)'"
            ":g='if(gt(val,${(42 - 30 * s).round()}),226,24)'"
            ":b='if(gt(val,${(42 - 30 * s).round()}),119,28)'",
        'gblur=sigma=${_n(0.5 + 1.0 * s)}',
        'format=yuv420p',
      ],
      'normal',
      0.3 + 0.7 * s,
    ),
    'body-rim-light' => (
      [
        'edgedetect=mode=colormix:low=${_n(0.1 - 0.06 * s)}'
            ':high=${_n(0.3 - 0.18 * s)}',
        // Warm the traced edges (rim-light colour cast).
        'colorchannelmixer=rr=${_n(1 + 0.7 * s)}'
            ':gg=${_n(1 + 0.25 * s)}:bb=${_n(1 - 0.4 * s)}',
        'unsharp=lx=3:ly=3:la=${_n(0.5 + 0.8 * s)}',
      ],
      'screen',
      0.3 + 0.6 * s,
    ),
    'body-contour-lines' => (
      [
        'format=gray',
        'edgedetect=low=${_n(0.09 - 0.05 * s)}'
            ':high=${_n(0.28 - 0.16 * s)}',
        // Hard threshold: contour lines, no soft glow.
        "lutrgb=r='if(gt(val,${(90 - 60 * s).round()}),255,0)'"
            ":g='if(gt(val,${(90 - 60 * s).round()}),255,0)'"
            ":b='if(gt(val,${(90 - 60 * s).round()}),200,0)'",
        'format=yuv420p',
      ],
      'screen',
      0.35 + 0.6 * s,
    ),
    'photo-duotone' => (
      [
        'format=gray',
        // Carbon shadows -> matte-lemon highlights ramp.
        "lutrgb=r='24+val*0.82':g='24+val*0.79':b='28+val*0.36'",
        'format=yuv420p',
      ],
      'normal',
      s,
    ),
    'photo-soft-glow' => (
      ['gblur=sigma=${_n(3 + 12 * s)}'],
      'screen',
      0.2 + 0.5 * s,
    ),
    _ => throw ArgumentError.value(id, 'id', 'not a fragment preset'),
  };
  // blend: top input passes through while enable is off, so
  // the original rides on top and all_opacity is the original's
  // share (1 - effect share) for normal mode. For screen mode
  // opacity scales the blend result the same way (measured in
  // tests: outside the range the frame is exactly original).
  return [
    '[$input]split=2[$orig][$fxIn]',
    '[$fxIn]${branch.join(',')}[$fxOut]',
    '[$orig][$fxOut]blend=all_mode=$mode'
        ':all_opacity=${_n((1 - opacity).clamp(0, 1).toDouble())}'
        '$enableArg[$output]',
  ];
}

/// FFmpeg chains applying [stack] in order from [inputLabel]
/// to [outputLabel] on a [width]x[height] stream. [enable]
/// gates the whole stack for effect-range clips (linear
/// filters get the timeline enable; fragments gate their
/// blend). Empty stack returns a single null chain.
List<String> libraryEffectChains(
  List<AppliedLibraryEffect> stack, {
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  required int width,
  required int height,
  String? enable,
}) {
  if (stack.isEmpty) return ['[$inputLabel]null[$outputLabel]'];
  for (final effect in stack) {
    if (effect.preset.segmentationPrerender) {
      throw StateError(
        'Effect "${effect.preset.label}" renders by classic '
        'segmentation in export pre-render, not as an FFmpeg '
        'fragment; it needs a pre-rendered base clip.',
      );
    }
  }
  final chains = <String>[];
  var current = inputLabel;
  for (var i = 0; i < stack.length; i++) {
    final effect = stack[i];
    final last = i == stack.length - 1;
    final out = last ? outputLabel : '${scratchPrefix}s$i';
    final linear = _linearFilters(effect.id, effect.strength, width, height);
    if (linear != null) {
      final gated = enable == null
          ? linear
          : [for (final f in linear) "$f:enable='$enable'"];
      chains.add('[$current]${gated.join(',')}[$out]');
    } else {
      chains.addAll(
        _fragmentChains(
          effect.id,
          effect.strength,
          current,
          out,
          '${scratchPrefix}f$i',
          enable: enable,
        ),
      );
    }
    current = out;
  }
  return chains;
}
