/// N4d track/effects wiring: masks, chroma key, blend modes, PiP,
/// stabilization and optical-flow slow motion in the app.
///
/// Models come from the existing pure-Dart packages —
/// `tongcut_colour` (Mask / ChromaKey / BlendMode / PipTransform,
/// S13) and `tongcut_track` (DeshakeSettings / OpticalFlowSettings,
/// S14) — which were model-only for these features: tested in
/// isolation, zero app imports, no UI, no export. This file is the
/// app glue: one JSON-safe clip-property convention that the
/// Effects sheet writes (undoable, via EditorController), the
/// preview stage describes/outlines, and the export planner
/// compiles into the FFmpeg filtergraph, so all three read the
/// same stored state and it round-trips the `.tongcut` format.
///
/// Property conventions (all optional; absent = identity):
/// - `mask`: Mask.toJson() (linear/circle/rect, feather, invert).
///   Alpha mask over the clip frame (overlay: the PiP/overlay box;
///   base: the canvas, revealing the canvas background).
/// - `chromaKey`: ChromaKey.toJson() (key colour, similarity,
///   blend, despill). Keys the clip to transparency.
/// - `blend`: `{mode: BlendMode.name, opacity: 0..1}`. Overlay
///   clips only: blends the composited overlay frame with the
///   frame below instead of alpha-over. HSL component modes
///   (hue/saturation/colour/luminosity) have no FFmpeg `blend`
///   equivalent and are refused at export, never substituted.
/// - `pip`: PipTransform.toJson(). Overlay clips only: position /
///   size / corner radius / opacity / flip for picture-in-picture
///   placement instead of the default fit-and-centre overlay.
/// - `stabilize`: DeshakeSettings.toJson(). FFmpeg `deshake`
///   (core libavfilter, LGPL) single-pass stabilization — the
///   honest engine path that exists today. The own two-pass route
///   needs a platform motion estimator that is NOT RUN / not
///   bundled; libvidstab is GPL and excluded.
/// - `opticalFlow`: bool. When the clip is slowed (speed < 1),
///   export synthesizes in-between frames with `minterpolate`
///   (core libavfilter) instead of duplicating frames.
///
/// Motion tracking + layer attach live in motion_tracking.dart
/// (classic-CV NCC tracker in `tongcut_track`, no AI); masks here
/// include custom-shape (polygon) and manual brush cutout.
///
/// Preview honesty: base-clip mask/chroma apply in the GPU
/// shader preview (measured parity, docs/PREVIEW_PARITY.md);
/// chroma despill previews as a labelled FFmpeg graph still.
/// Overlay blend/PiP/stabilize/optical-flow are listed/outlined
/// at export geometry, labelled export-applied; the preview
/// never shows the un-effected frame as if it were the result.
library;

import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_track/tongcut_track.dart' as track;

/// Clip property keys (see header).
const String maskProperty = 'mask';
const String chromaKeyProperty = 'chromaKey';
const String blendProperty = 'blend';
const String pipProperty = 'pip';
const String stabilizeProperty = 'stabilize';
const String opticalFlowProperty = 'opticalFlow';

/// All property keys this feature owns, for clear-all writes.
const List<String> trackEffectProperties = [
  maskProperty,
  chromaKeyProperty,
  blendProperty,
  pipProperty,
  stabilizeProperty,
  opticalFlowProperty,
];

/// Blend modes the Effects sheet offers: the FFmpeg-expressible
/// editor set. The full enum (incl. HSL modes) still parses from
/// stored projects; HSL modes refuse at export with the reason.
const List<colour.BlendMode> uiBlendModes = [
  colour.BlendMode.normal,
  colour.BlendMode.darken,
  colour.BlendMode.multiply,
  colour.BlendMode.burn,
  colour.BlendMode.lighten,
  colour.BlendMode.screen,
  colour.BlendMode.dodge,
  colour.BlendMode.addition,
  colour.BlendMode.subtract,
  colour.BlendMode.divide,
  colour.BlendMode.overlay,
  colour.BlendMode.softLight,
  colour.BlendMode.hardLight,
  colour.BlendMode.vividLight,
  colour.BlendMode.linearLight,
  colour.BlendMode.pinLight,
  colour.BlendMode.hardMix,
  colour.BlendMode.difference,
  colour.BlendMode.exclusion,
  colour.BlendMode.negation,
  colour.BlendMode.reflect,
  colour.BlendMode.glow,
  colour.BlendMode.phoenix,
  colour.BlendMode.average,
  colour.BlendMode.grainMerge,
  colour.BlendMode.grainExtract,
];

/// One clip's N4d effect settings. Identity = all defaults.
class ClipTrackEffects {
  const ClipTrackEffects({
    this.mask,
    this.chromaKey,
    this.blendMode = colour.BlendMode.normal,
    this.blendOpacity = 1,
    this.pip,
    this.stabilize,
    this.opticalFlow = false,
  });

  final colour.Mask? mask;
  final colour.ChromaKey? chromaKey;

  /// Overlay-only compositing mode; [colour.BlendMode.normal] with
  /// opacity 1 is the identity (plain alpha-over overlay).
  final colour.BlendMode blendMode;
  final double blendOpacity;

  /// Overlay-only PiP placement; null = fit-and-centre overlay.
  final colour.PipTransform? pip;

  /// Deshake stabilization; null = off.
  final track.DeshakeSettings? stabilize;

  /// Synthesize slow-motion frames with minterpolate in export.
  final bool opticalFlow;

  bool get isIdentity =>
      mask == null &&
      chromaKey == null &&
      blendMode == colour.BlendMode.normal &&
      blendOpacity == 1 &&
      pip == null &&
      stabilize == null &&
      !opticalFlow;

  bool get hasBlend =>
      blendMode != colour.BlendMode.normal || blendOpacity != 1;

  ClipTrackEffects copyWith({
    colour.Mask? mask,
    bool clearMask = false,
    colour.ChromaKey? chromaKey,
    bool clearChromaKey = false,
    colour.BlendMode? blendMode,
    double? blendOpacity,
    colour.PipTransform? pip,
    bool clearPip = false,
    track.DeshakeSettings? stabilize,
    bool clearStabilize = false,
    bool? opticalFlow,
  }) => ClipTrackEffects(
    mask: clearMask ? null : (mask ?? this.mask),
    chromaKey: clearChromaKey ? null : (chromaKey ?? this.chromaKey),
    blendMode: blendMode ?? this.blendMode,
    blendOpacity: blendOpacity ?? this.blendOpacity,
    pip: clearPip ? null : (pip ?? this.pip),
    stabilize: clearStabilize ? null : (stabilize ?? this.stabilize),
    opticalFlow: opticalFlow ?? this.opticalFlow,
  );

  /// Property map for EditorController.updateClip: every owned key
  /// is present, null clears it, so one undoable write replaces the
  /// whole effect set atomically.
  Map<String, Object?> toProperties() => {
    maskProperty: mask?.toJson(),
    chromaKeyProperty: chromaKey?.toJson(),
    blendProperty: hasBlend
        ? {'mode': blendMode.name, 'opacity': blendOpacity}
        : null,
    pipProperty: pip?.toJson(),
    stabilizeProperty: stabilize?.toJson(),
    opticalFlowProperty: opticalFlow ? true : null,
  };

  /// Short human labels for preview layers / status, in apply
  /// order. Empty for identity.
  List<String> describe() => [
    if (stabilize != null) 'stabilize',
    if (opticalFlow) 'optical-flow',
    if (chromaKey != null) 'chroma',
    if (mask != null) 'mask-${mask!.toJson()['type']}',
    if (pip != null) 'pip',
    if (hasBlend) 'blend-${blendMode.name}',
  ];

  @override
  bool operator ==(Object other) =>
      other is ClipTrackEffects &&
      other.mask == mask &&
      other.chromaKey == chromaKey &&
      other.blendMode == blendMode &&
      other.blendOpacity == blendOpacity &&
      other.pip == pip &&
      other.stabilize == stabilize &&
      other.opticalFlow == opticalFlow;

  @override
  int get hashCode => Object.hash(
    mask,
    chromaKey,
    blendMode,
    blendOpacity,
    pip,
    stabilize,
    opticalFlow,
  );
}

Map<String, Object?> _asMap(Object? raw, String key) {
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException(
    'clip $key property must be an object, got ${raw.runtimeType}',
  );
}

/// Effects stored on [clip], identity when absent. Throws
/// [FormatException] on unreadable data — export refuses with the
/// reason; the editor fails closed to identity with a status note.
/// Never silently pretend an unreadable effect applied.
ClipTrackEffects trackEffectsForClip(core.Clip? clip) {
  if (clip == null) return const ClipTrackEffects();
  final p = clip.properties;
  colour.Mask? mask;
  if (p[maskProperty] != null) {
    mask = colour.Mask.fromJson(_asMap(p[maskProperty], maskProperty));
  }
  colour.ChromaKey? chroma;
  if (p[chromaKeyProperty] != null) {
    chroma = colour.ChromaKey.fromJson(
      _asMap(p[chromaKeyProperty], chromaKeyProperty),
    );
  }
  var blendMode = colour.BlendMode.normal;
  var blendOpacity = 1.0;
  if (p[blendProperty] != null) {
    final json = _asMap(p[blendProperty], blendProperty);
    final mode = json['mode'];
    if (mode is! String) {
      throw const FormatException('clip blend.mode must be a string');
    }
    blendMode = colour.BlendMode.fromName(mode);
    final opacity = json['opacity'];
    if (opacity != null) {
      if (opacity is! num || opacity < 0 || opacity > 1) {
        throw FormatException(
          'clip blend.opacity must be in 0..1, got $opacity',
        );
      }
      blendOpacity = opacity.toDouble();
    }
  }
  colour.PipTransform? pip;
  if (p[pipProperty] != null) {
    pip = colour.PipTransform.fromJson(_asMap(p[pipProperty], pipProperty));
  }
  track.DeshakeSettings? stabilize;
  if (p[stabilizeProperty] != null) {
    stabilize = track.DeshakeSettings.fromJson(
      _asMap(p[stabilizeProperty], stabilizeProperty),
    );
  }
  final optical = p[opticalFlowProperty];
  if (optical != null && optical is! bool) {
    throw FormatException(
      'clip $opticalFlowProperty property must be a bool, got $optical',
    );
  }
  return ClipTrackEffects(
    mask: mask,
    chromaKey: chroma,
    blendMode: blendMode,
    blendOpacity: blendOpacity,
    pip: pip,
    stabilize: stabilize,
    opticalFlow: optical as bool? ?? false,
  );
}

/// Fail-soft read for UI/preview: identity when unreadable. Export
/// uses [trackEffectsForClip] and refuses instead.
ClipTrackEffects trackEffectsForClipOrIdentity(core.Clip? clip) {
  try {
    return trackEffectsForClip(clip);
  } on Object {
    return const ClipTrackEffects();
  }
}

/// Default mask for [type] when the user first picks it in the UI.
colour.Mask defaultMask(String type) => switch (type) {
  'linear' => colour.LinearMask(),
  'circle' => colour.CircleMask(radiusX: 0.35, radiusY: 0.35),
  'rect' => colour.RectMask(width: 0.7, height: 0.7, cornerRadius: 0.05),
  // Starter custom shape / brush stroke the editor canvas then
  // replaces with the user's own points/strokes.
  'polygon' => colour.PolygonMask(
    points: const [
      (x: 0.3, y: 0.25),
      (x: 0.7, y: 0.25),
      (x: 0.8, y: 0.6),
      (x: 0.55, y: 0.8),
      (x: 0.25, y: 0.65),
    ],
  ),
  'brush' => colour.BrushMask(
    strokes: [
      colour.BrushStroke(
        points: const [(x: 0.35, y: 0.5), (x: 0.5, y: 0.5), (x: 0.65, y: 0.5)],
        radius: 0.12,
      ),
    ],
  ),
  _ => throw ArgumentError.value(
    type,
    'type',
    'linear/circle/rect/polygon/brush',
  ),
};

/// Default chroma key (green screen) for first enable in the UI.
colour.ChromaKey defaultChromaKey() => colour.ChromaKey(
  keyColor: const colour.RgbColor(0, 255, 0),
  similarity: 0.15,
  blend: 0.1,
  spill: 0.5,
);

/// Stabilization presets offered in the UI, by label.
const Map<String, track.DeshakeSettings> stabilizePresets = {
  'light': track.DeshakeSettings.light,
  'standard': track.DeshakeSettings(),
  'strong': track.DeshakeSettings.strong,
};

/// Label of the preset [settings] matches, or 'custom'.
String stabilizePresetLabel(track.DeshakeSettings? settings) {
  if (settings == null) return 'off';
  for (final entry in stabilizePresets.entries) {
    if (entry.value == settings) return entry.key;
  }
  return 'custom';
}
