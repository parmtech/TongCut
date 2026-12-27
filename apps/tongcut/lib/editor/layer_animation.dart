/// Layer animation in / out / combo for every layer type (own
/// presets, preview = export).
///
/// One stored set per clip (JSON-safe clip property
/// [layerAnimationProperty], round-trips the `.tongcut` draft):
/// an entrance preset + duration, an exit preset + duration, and
/// a combo (looping) preset that runs for the whole clip. The
/// same analytic formulas drive every consumer:
///
/// - base video/photo + overlay/sticker-media clips: sampled
///   into the shared motion node (motion_edit.dart), so the GPU
///   shader / CPU preview and the FFmpeg export expressions
///   encode the identical sampled curve;
/// - text/caption/word-sticker clips: drawtext alpha / x / y /
///   fontsize expressions from [layerAnimExpressions], preview
///   overlay evaluates [evaluateLayerAnimation] at the playhead
///   (rotation presets are refused for drawtext layers — FFmpeg
///   drawtext cannot rotate — and the sheet disables them);
/// - shape stickers: scale/rotate/alpha + overlay x/y
///   expressions, preview paints the same transform;
/// - audio clips: the opacity component becomes a volume
///   envelope (preview mix gain and export mix share it);
///   visual-only presets are disabled in the sheet for audio;
/// - effect-range / adjustment layers: the opacity component
///   is the effect-strength envelope (maskedmerge mix), so an
///   effect can fade/pulse in and out over its range.
///
/// Text clips keep their separate text animation (typewriter
/// etc., text_animation.dart); layer animation composes with it
/// (offsets add, opacity/scale multiply).
///
/// Unreadable stored data throws [FormatException] naming the
/// clip — export refuses honestly instead of silently dropping
/// the animation; preview/UI use the OrNone variant.
library;

import 'dart:math' as math;

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart' show formatFilterNumber;

/// Clip property holding the [LayerAnimationSet] JSON.
const String layerAnimationProperty = 'layerAnimation';

/// Entrance presets (own). Labels are slot-specific in the UI.
enum LayerAnimIn {
  none,
  fade,
  slideLeft, // enters from the left
  slideRight, // enters from the right
  slideUp, // enters from below, moving up
  slideDown, // enters from above, moving down
  zoom, // grows from small
  pop, // overshoot scale settle
  spin, // rotates in while fading
  drop, // falls in from above with a bounce settle
  swing, // rotation oscillation settling to rest
  softZoom, // slow grow + fade
}

/// Exit presets (own).
enum LayerAnimOut {
  none,
  fade,
  slideLeft, // exits to the left
  slideRight,
  slideUp, // exits upward
  slideDown,
  zoom, // grows while fading out
  shrink, // shrinks while fading out
  pop, // quick overshoot then shrink away
  spin,
  drop, // falls away downward
  swing,
}

/// Combo (looping, whole-clip) presets (own).
enum LayerAnimCombo {
  none,
  pulse, // scale breathing
  float, // gentle vertical bob
  sway, // rotation sway
  spin, // continuous rotation
  shake, // fast small horizontal shake
  bounce, // vertical bounce
  drift, // slow horizontal pan back and forth
  flicker, // opacity flicker
  heartbeat, // double-thump scale
}

/// True when the preset has a rotation component (drawtext
/// layers cannot honour it).
bool layerAnimInRotates(LayerAnimIn p) =>
    p == LayerAnimIn.spin || p == LayerAnimIn.swing;
bool layerAnimOutRotates(LayerAnimOut p) =>
    p == LayerAnimOut.spin || p == LayerAnimOut.swing;
bool layerAnimComboRotates(LayerAnimCombo p) =>
    p == LayerAnimCombo.spin || p == LayerAnimCombo.sway;

/// Presets whose meaning is visual-only (no opacity/volume
/// component an audio layer could honour).
bool layerAnimInVisualOnly(LayerAnimIn p) => switch (p) {
  LayerAnimIn.none ||
  LayerAnimIn.fade ||
  LayerAnimIn.zoom ||
  LayerAnimIn.pop ||
  LayerAnimIn.softZoom => false,
  _ => true,
};
bool layerAnimOutVisualOnly(LayerAnimOut p) => switch (p) {
  LayerAnimOut.none ||
  LayerAnimOut.fade ||
  LayerAnimOut.zoom ||
  LayerAnimOut.shrink ||
  LayerAnimOut.pop => false,
  _ => true,
};
bool layerAnimComboVisualOnly(LayerAnimCombo p) => switch (p) {
  LayerAnimCombo.none ||
  LayerAnimCombo.pulse ||
  LayerAnimCombo.flicker ||
  LayerAnimCombo.heartbeat => false,
  _ => true,
};

/// One clip's layer animation set. Identity = all none.
class LayerAnimationSet {
  const LayerAnimationSet({
    this.animationIn = LayerAnimIn.none,
    this.inDurationMs = 500,
    this.animationOut = LayerAnimOut.none,
    this.outDurationMs = 500,
    this.combo = LayerAnimCombo.none,
  });

  static const LayerAnimationSet none = LayerAnimationSet();

  final LayerAnimIn animationIn;
  final int inDurationMs;
  final LayerAnimOut animationOut;
  final int outDurationMs;
  final LayerAnimCombo combo;

  bool get isActive =>
      animationIn != LayerAnimIn.none ||
      animationOut != LayerAnimOut.none ||
      combo != LayerAnimCombo.none;

  bool get rotates =>
      layerAnimInRotates(animationIn) ||
      layerAnimOutRotates(animationOut) ||
      layerAnimComboRotates(combo);

  LayerAnimationSet copyWith({
    LayerAnimIn? animationIn,
    int? inDurationMs,
    LayerAnimOut? animationOut,
    int? outDurationMs,
    LayerAnimCombo? combo,
  }) => LayerAnimationSet(
    animationIn: animationIn ?? this.animationIn,
    inDurationMs: (inDurationMs ?? this.inDurationMs).clamp(100, 3000),
    animationOut: animationOut ?? this.animationOut,
    outDurationMs: (outDurationMs ?? this.outDurationMs).clamp(100, 3000),
    combo: combo ?? this.combo,
  );

  Map<String, Object?> toJson() => {
    'in': animationIn.name,
    'inMs': inDurationMs,
    'out': animationOut.name,
    'outMs': outDurationMs,
    'combo': combo.name,
  };

  factory LayerAnimationSet.fromJson(Map<String, Object?> json) {
    T pick<T extends Enum>(List<T> values, Object? raw, String key) {
      for (final v in values) {
        if (v.name == raw) return v;
      }
      throw FormatException('layerAnimation.$key unknown preset "$raw"');
    }

    int ms(Object? raw, String key) {
      if (raw == null) return 500;
      if (raw is! num || raw < 50 || raw > 10000) {
        throw FormatException('layerAnimation.$key must be 50..10000ms');
      }
      return raw.round();
    }

    return LayerAnimationSet(
      animationIn: pick(LayerAnimIn.values, json['in'] ?? 'none', 'in'),
      inDurationMs: ms(json['inMs'], 'inMs'),
      animationOut: pick(LayerAnimOut.values, json['out'] ?? 'none', 'out'),
      outDurationMs: ms(json['outMs'], 'outMs'),
      combo: pick(LayerAnimCombo.values, json['combo'] ?? 'none', 'combo'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LayerAnimationSet &&
      other.animationIn == animationIn &&
      other.inDurationMs == inDurationMs &&
      other.animationOut == animationOut &&
      other.outDurationMs == outDurationMs &&
      other.combo == combo;

  @override
  int get hashCode => Object.hash(
    animationIn,
    inDurationMs,
    animationOut,
    outDurationMs,
    combo,
  );
}

/// Animation set stored on [clip] (none when absent). Throws
/// [FormatException] naming the clip on unreadable data.
LayerAnimationSet layerAnimationForClip(core.Clip clip) {
  final raw = clip.properties[layerAnimationProperty];
  if (raw == null) return LayerAnimationSet.none;
  if (raw is! Map) {
    throw FormatException(
      'Clip "${clip.label}" has unreadable layer animation data; '
      'fix or remove its animation before exporting.',
    );
  }
  try {
    return LayerAnimationSet.fromJson(raw.cast<String, Object?>());
  } on FormatException catch (e) {
    throw FormatException(
      'Clip "${clip.label}" has unreadable layer animation data '
      '(${e.message}); fix or remove its animation before exporting.',
    );
  }
}

/// Fail-soft variant for preview/UI.
LayerAnimationSet layerAnimationForClipOrNone(core.Clip? clip) {
  if (clip == null) return LayerAnimationSet.none;
  try {
    return layerAnimationForClip(clip);
  } on FormatException {
    return LayerAnimationSet.none;
  }
}

/// Property map storing [set] (null clears, so plain clips keep
/// their exact legacy property set).
Map<String, Object?> layerAnimationProperties(LayerAnimationSet set) => {
  layerAnimationProperty: set.isActive ? set.toJson() : null,
};

/// Short human label, e.g. `pop in · fade out · pulse combo`.
String describeLayerAnimation(LayerAnimationSet set) {
  if (!set.isActive) return 'no animation';
  return [
    if (set.animationIn != LayerAnimIn.none) '${set.animationIn.name} in',
    if (set.animationOut != LayerAnimOut.none) '${set.animationOut.name} out',
    if (set.combo != LayerAnimCombo.none) '${set.combo.name} combo',
  ].join(' · ');
}

/// Resolved animation transform at one instant. [dx]/[dy] are
/// canvas fractions (motion offset units: 0.5 = canvas edge),
/// [scale]/[opacity] multipliers, [rotationDeg] additive.
class LayerAnimTransform {
  const LayerAnimTransform({
    this.dx = 0,
    this.dy = 0,
    this.scale = 1,
    this.rotationDeg = 0,
    this.opacity = 1,
  });

  static const identity = LayerAnimTransform();

  final double dx;
  final double dy;
  final double scale;
  final double rotationDeg;
  final double opacity;

  bool get isIdentity =>
      dx == 0 && dy == 0 && scale == 1 && rotationDeg == 0 && opacity == 1;
}

/// Effective in/out durations (seconds) for a clip of
/// [clipDuration]: when in+out would overlap the clip, both
/// scale down proportionally so they exactly meet — the same
/// clamp preview and export apply.
({double inSec, double outSec}) layerAnimWindows(
  LayerAnimationSet set,
  Duration clipDuration,
) {
  final total = clipDuration.inMicroseconds / 1e6;
  var inSec = set.animationIn == LayerAnimIn.none
      ? 0.0
      : set.inDurationMs / 1000;
  var outSec = set.animationOut == LayerAnimOut.none
      ? 0.0
      : set.outDurationMs / 1000;
  final sum = inSec + outSec;
  if (sum > total && sum > 0) {
    inSec *= total / sum;
    outSec *= total / sum;
  }
  return (inSec: inSec, outSec: outSec);
}

double _easeOutCubic(double p) => 1 - math.pow(1 - p, 3).toDouble();
double _easeInCubic(double p) => p * p * p;

/// Bounce settle curve: 0 at p=0, 1 at p=1, overshoot-free
/// bounce near the end (classic easeOutBounce constants).
double _easeOutBounce(double p) {
  const n1 = 7.5625;
  const d1 = 2.75;
  if (p < 1 / d1) return n1 * p * p;
  if (p < 2 / d1) {
    final q = p - 1.5 / d1;
    return n1 * q * q + 0.75;
  }
  if (p < 2.5 / d1) {
    final q = p - 2.25 / d1;
    return n1 * q * q + 0.9375;
  }
  final q = p - 2.625 / d1;
  return n1 * q * q + 0.984375;
}

/// Evaluates [set] at clip-local [localTime] for a clip of
/// [clipDuration]. This is the one formula set; the FFmpeg
/// expressions in [layerAnimExpressions] encode the same maths
/// (sampled motion tracks evaluate this function directly).
LayerAnimTransform evaluateLayerAnimation(
  LayerAnimationSet set,
  Duration clipDuration,
  Duration localTime,
) {
  if (!set.isActive) return LayerAnimTransform.identity;
  final total = clipDuration.inMicroseconds / 1e6;
  final t = (localTime.inMicroseconds / 1e6).clamp(0.0, total);
  final w = layerAnimWindows(set, clipDuration);
  var dx = 0.0, dy = 0.0, scale = 1.0, rot = 0.0, opacity = 1.0;

  // Entrance: p 0->1 over the in window, identity afterwards.
  var envelope = 1.0;
  if (w.inSec > 0 && t < w.inSec) {
    final p = t / w.inSec;
    final e = _easeOutCubic(p);
    envelope = math.min(envelope, e);
    switch (set.animationIn) {
      case LayerAnimIn.none:
        break;
      case LayerAnimIn.fade:
        opacity *= e;
      case LayerAnimIn.slideLeft:
        dx += -0.6 * (1 - e);
      case LayerAnimIn.slideRight:
        dx += 0.6 * (1 - e);
      case LayerAnimIn.slideUp:
        dy += 0.6 * (1 - e);
      case LayerAnimIn.slideDown:
        dy += -0.6 * (1 - e);
      case LayerAnimIn.zoom:
        scale *= 0.2 + 0.8 * e;
        opacity *= e;
      case LayerAnimIn.pop:
        // Overshoot: 0.3 -> 1.12 -> 1.
        scale *= p < 0.7
            ? 0.3 + (1.12 - 0.3) * _easeOutCubic(p / 0.7)
            : 1.12 - 0.12 * _easeOutCubic((p - 0.7) / 0.3);
        opacity *= math.min(1, p * 3);
      case LayerAnimIn.spin:
        rot += -180 * (1 - e);
        scale *= 0.5 + 0.5 * e;
        opacity *= e;
      case LayerAnimIn.drop:
        dy += -0.7 * (1 - _easeOutBounce(p));
        opacity *= math.min(1, p * 4);
      case LayerAnimIn.swing:
        rot += 24 * (1 - p) * math.sin(p * math.pi * 3);
        opacity *= math.min(1, p * 3);
      case LayerAnimIn.softZoom:
        scale *= 0.85 + 0.15 * e;
        opacity *= e;
    }
  }
  // Exit: q 0->1 over the out window, identity before it.
  if (w.outSec > 0 && t > total - w.outSec) {
    final q = ((t - (total - w.outSec)) / w.outSec).clamp(0.0, 1.0);
    final e = _easeInCubic(q);
    envelope = math.min(envelope, 1 - e);
    switch (set.animationOut) {
      case LayerAnimOut.none:
        break;
      case LayerAnimOut.fade:
        opacity *= 1 - e;
      case LayerAnimOut.slideLeft:
        dx += -0.6 * e;
      case LayerAnimOut.slideRight:
        dx += 0.6 * e;
      case LayerAnimOut.slideUp:
        dy += -0.6 * e;
      case LayerAnimOut.slideDown:
        dy += 0.6 * e;
      case LayerAnimOut.zoom:
        scale *= 1 + 0.8 * e;
        opacity *= 1 - e;
      case LayerAnimOut.shrink:
        scale *= 1 - 0.8 * e;
        opacity *= 1 - e;
      case LayerAnimOut.pop:
        scale *= q < 0.35
            ? 1 + 0.15 * _easeOutCubic(q / 0.35)
            : 1.15 - 1.15 * _easeInCubic((q - 0.35) / 0.65);
        opacity *= 1 - math.max(0, (q - 0.35) / 0.65);
      case LayerAnimOut.spin:
        rot += 180 * e;
        scale *= 1 - 0.5 * e;
        opacity *= 1 - e;
      case LayerAnimOut.drop:
        dy += 0.7 * e;
        opacity *= 1 - q * q;
      case LayerAnimOut.swing:
        rot += 24 * q * math.sin(q * math.pi * 3);
        opacity *= 1 - e;
    }
  }
  // Combo loop, amplitude faded by the in/out envelope so it
  // never fights the entrance/exit.
  if (set.combo != LayerAnimCombo.none) {
    final a = envelope;
    switch (set.combo) {
      case LayerAnimCombo.none:
        break;
      case LayerAnimCombo.pulse:
        scale *= 1 + a * 0.06 * math.sin(2 * math.pi * t / 1.0);
      case LayerAnimCombo.float:
        dy += a * 0.02 * math.sin(2 * math.pi * t / 2.4);
      case LayerAnimCombo.sway:
        rot += a * 4 * math.sin(2 * math.pi * t / 2.0);
      case LayerAnimCombo.spin:
        rot += 90 * t; // quarter turn per second, continuous
      case LayerAnimCombo.shake:
        dx += a * 0.008 * math.sin(2 * math.pi * t / 0.09);
      case LayerAnimCombo.bounce:
        dy += -a * 0.03 * (math.sin(2 * math.pi * t / 0.8)).abs();
      case LayerAnimCombo.drift:
        dx += a * 0.05 * math.sin(2 * math.pi * t / 6.0);
      case LayerAnimCombo.flicker:
        opacity *= 1 - a * 0.35 * (0.5 + 0.5 * math.sin(2 * math.pi * t / 0.5));
      case LayerAnimCombo.heartbeat:
        final phase = (t % 1.2) / 1.2;
        final thump =
            math.exp(-math.pow((phase - 0.12) / 0.05, 2).toDouble()) +
            0.6 * math.exp(-math.pow((phase - 0.32) / 0.05, 2).toDouble());
        scale *= 1 + a * 0.07 * thump;
    }
  }
  return LayerAnimTransform(
    dx: dx,
    dy: dy,
    scale: scale.clamp(0.01, 8).toDouble(),
    rotationDeg: rot,
    opacity: opacity.clamp(0.0, 1.0).toDouble(),
  );
}

/// FFmpeg expressions for the transform components, in terms of
/// clip-local seconds variable [localVar] (e.g. `(t-1.5)` or
/// `T` for geq). Encodes [evaluateLayerAnimation] analytically
/// (bounce/heartbeat use the same piecewise formulas). Only
/// components the set actually animates differ from identity
/// constants, so callers can skip identity parts.
({String dx, String dy, String scale, String rotationDeg, String opacity})
layerAnimExpressions(
  LayerAnimationSet set,
  Duration clipDuration, {
  required String localVar,
}) {
  if (!set.isActive) {
    return (dx: '0', dy: '0', scale: '1', rotationDeg: '0', opacity: '1');
  }
  String n(double v) => formatFilterNumber(v);
  final total = clipDuration.inMicroseconds / 1e6;
  final w = layerAnimWindows(set, clipDuration);
  final L = 'clip(if(isnan($localVar),0,$localVar),0,${n(total)})';
  // Progress expressions, clamped to their windows.
  final p = w.inSec > 0 ? 'clip($L/${n(w.inSec)},0,1)' : '1';
  final q = w.outSec > 0
      ? 'clip(($L-${n(total - w.outSec)})/${n(w.outSec)},0,1)'
      : '0';
  final eIn = '(1-pow(1-($p),3))'; // easeOutCubic(p)
  final eOut = 'pow($q,3)'; // easeInCubic(q)
  final envelope =
      'min(${w.inSec > 0 ? eIn : '1'},${w.outSec > 0 ? '(1-$eOut)' : '1'})';
  String bounce(String x) {
    // easeOutBounce piecewise (same constants as Dart).
    String seg(double from, double centre, double base) =>
        '(7.5625*pow(($x)-${n(centre)},2)+${n(base)})';
    return 'if(lt($x,0.363636),7.5625*pow($x,2),'
        'if(lt($x,0.727273),${seg(0, 0.545455, 0.75)},'
        'if(lt($x,0.909091),${seg(0, 0.818182, 0.9375)},'
        '${seg(0, 0.954545, 0.984375)})))';
  }

  final dx = <String>[];
  final dy = <String>[];
  final scale = <String>[];
  final rot = <String>[];
  final opacity = <String>[];

  if (w.inSec > 0) {
    switch (set.animationIn) {
      case LayerAnimIn.none:
        break;
      case LayerAnimIn.fade:
        opacity.add(eIn);
      case LayerAnimIn.slideLeft:
        dx.add('(-0.6*(1-$eIn))');
      case LayerAnimIn.slideRight:
        dx.add('(0.6*(1-$eIn))');
      case LayerAnimIn.slideUp:
        dy.add('(0.6*(1-$eIn))');
      case LayerAnimIn.slideDown:
        dy.add('(-0.6*(1-$eIn))');
      case LayerAnimIn.zoom:
        scale.add('(0.2+0.8*$eIn)');
        opacity.add(eIn);
      case LayerAnimIn.pop:
        scale.add(
          'if(lt($p,0.7),0.3+0.82*(1-pow(1-($p)/0.7,3)),'
          '1.12-0.12*(1-pow(1-(($p)-0.7)/0.3,3)))',
        );
        opacity.add('min(1,($p)*3)');
      case LayerAnimIn.spin:
        rot.add('(-180*(1-$eIn))');
        scale.add('(0.5+0.5*$eIn)');
        opacity.add(eIn);
      case LayerAnimIn.drop:
        dy.add('(-0.7*(1-${bounce(p)}))');
        opacity.add('min(1,($p)*4)');
      case LayerAnimIn.swing:
        rot.add('(24*(1-($p))*sin(($p)*9.424778))');
        opacity.add('min(1,($p)*3)');
      case LayerAnimIn.softZoom:
        scale.add('(0.85+0.15*$eIn)');
        opacity.add(eIn);
    }
  }
  if (w.outSec > 0) {
    switch (set.animationOut) {
      case LayerAnimOut.none:
        break;
      case LayerAnimOut.fade:
        opacity.add('(1-$eOut)');
      case LayerAnimOut.slideLeft:
        dx.add('(-0.6*$eOut)');
      case LayerAnimOut.slideRight:
        dx.add('(0.6*$eOut)');
      case LayerAnimOut.slideUp:
        dy.add('(-0.6*$eOut)');
      case LayerAnimOut.slideDown:
        dy.add('(0.6*$eOut)');
      case LayerAnimOut.zoom:
        scale.add('(1+0.8*$eOut)');
        opacity.add('(1-$eOut)');
      case LayerAnimOut.shrink:
        scale.add('(1-0.8*$eOut)');
        opacity.add('(1-$eOut)');
      case LayerAnimOut.pop:
        scale.add(
          'if(lt($q,0.35),1+0.15*(1-pow(1-($q)/0.35,3)),'
          '1.15-1.15*pow((($q)-0.35)/0.65,3))',
        );
        opacity.add('(1-max(0,(($q)-0.35)/0.65))');
      case LayerAnimOut.spin:
        rot.add('(180*$eOut)');
        scale.add('(1-0.5*$eOut)');
        opacity.add('(1-$eOut)');
      case LayerAnimOut.drop:
        dy.add('(0.7*$eOut)');
        opacity.add('(1-pow($q,2))');
      case LayerAnimOut.swing:
        rot.add('(24*($q)*sin(($q)*9.424778))');
        opacity.add('(1-$eOut)');
    }
  }
  if (set.combo != LayerAnimCombo.none) {
    final a = '($envelope)';
    switch (set.combo) {
      case LayerAnimCombo.none:
        break;
      case LayerAnimCombo.pulse:
        scale.add('(1+$a*0.06*sin(6.283185*$L))');
      case LayerAnimCombo.float:
        dy.add('($a*0.02*sin(2.617994*$L))');
      case LayerAnimCombo.sway:
        rot.add('($a*4*sin(3.141593*$L))');
      case LayerAnimCombo.spin:
        rot.add('(90*$L)');
      case LayerAnimCombo.shake:
        dx.add('($a*0.008*sin(69.81317*$L))');
      case LayerAnimCombo.bounce:
        dy.add('(-$a*0.03*abs(sin(7.853982*$L)))');
      case LayerAnimCombo.drift:
        dx.add('($a*0.05*sin(1.047198*$L))');
      case LayerAnimCombo.flicker:
        opacity.add('(1-$a*0.35*(0.5+0.5*sin(12.566371*$L)))');
      case LayerAnimCombo.heartbeat:
        scale.add(
          '(1+$a*0.07*(exp(-pow((mod($L,1.2)/1.2-0.12)/0.05,2))'
          '+0.6*exp(-pow((mod($L,1.2)/1.2-0.32)/0.05,2))))',
        );
    }
  }
  String sum(List<String> parts) =>
      parts.isEmpty ? '0' : '(${parts.join('+')})';
  String product(List<String> parts) =>
      parts.isEmpty ? '1' : '(${parts.join('*')})';
  return (
    dx: sum(dx),
    dy: sum(dy),
    scale: 'clip(${product(scale)},0.01,8)',
    rotationDeg: sum(rot),
    opacity: 'clip(${product(opacity)},0,1)',
  );
}
