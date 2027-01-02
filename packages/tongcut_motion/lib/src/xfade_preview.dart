/// Shaped-transition preview model (slice A): per-pixel incoming
/// alpha (+ overlay / transform / blur terms) for every FFmpeg
/// `xfade` primitive the transition pack can name, reverse-measured
/// against FFmpeg 9.1 xfade on synthetic black->white / white->black
/// frames (docs/PREVIEW_PARITY.md; re-measured by
/// `tool/xfade_parity_check.dart` in this package).
///
/// Before this, the stage preview blended shaped transitions
/// generically (opacity / clip geometry for a subset, plain opacity
/// for the rest: rectcrop, distance, fadegrays, diagbl/br,
/// smoothup/down, vert/horz open/close, slices, squeezev, dissolve,
/// pixelize). The model below is the measured geometry:
///
/// - Soft shaped primitives (circleopen/close, vert/horz
///   open/close, smooth*) are cosine windows over a normalised
///   coordinate, e.g. vertopen alpha =
///   `(1+cos(2*pi*(|u-0.5|-p+0.5)))/2` clamped, smoothleft alpha =
///   `(1+cos(pi*((1-u)-(2p-1))))/2` clamped. Circle/diag/radial
///   use a remapped progress (their measured alpha lags linear p).
/// - Dissolve is a per-pixel threshold on the exact float32 sin
///   hash FFmpeg uses: `fract(sin(x*12.9898 + y*78.233) *
///   43758.5453)`, emulated in float32 so the pattern matches
///   export pixel-for-pixel at stage resolution (measured
///   thresholds match to ~0.004 on the first row; residual is
///   C `sinf` vs Dart `sin` ulp differences).
/// - Fadeblack/fadewhite are NOT half-and-half through the colour:
///   measured, the outgoing clip is gone by p~0.2 and the incoming
///   clip fades in over the remaining ~80% (smoothstep fits below).
///   The sample expresses that as incoming alpha + a black/white
///   overlay alpha over the outgoing stage, which composites to
///   the same coefficients.
/// - Circlecrop/rectcrop show the outgoing clip cropped over
///   black for the first half, then the incoming clip cropped
///   over black; expressed as overlay + incoming alpha.
/// - Squeezeh incoming fills top/bottom bands (measured; the old
///   preview put side bands, which is squeezev).
///
/// Slice F closed the remaining alpha geometry: distance is
/// the exact threshold model (alpha = p, switching to 1 at
/// p > 1 - d_yuv), slice alpha is the exact 10-strip coverage
/// model, fadeblack/white coefficients are measured tables,
/// radial/circle progress remaps refit, pixelize block and
/// hblur sigma refit from coordinate frames, zoomin alpha/
/// scale exact, hard edges use xfade's pixel/size convention.
/// Honest approximations remaining, labelled in
/// docs/PREVIEW_PARITY.md: within-strip slice sampling
/// offsets, pixelize block sampling phase, fadegrays outgoing
/// desaturation (incoming factor carried), distance with the
/// widget's assumed mid colour distance (no outgoing pixels),
/// and outgoing squeeze/zoom sampling. Device NOT RUN.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One pixel's transition compositing terms at progress [p].
class XfadePreviewSample {
  const XfadePreviewSample({
    required this.incomingAlpha,
    this.overlayAlpha = 0,
    this.overlayRgb = 0x000000,
    this.incomingScale = 1,
    this.incomingOffsetX = 0,
    this.incomingOffsetY = 0,
    this.blurSigmaFraction = 0,
    this.pixelizeBlock = 1,
    this.desaturationFactor = 1,
  });

  /// Alpha of the incoming frame over (outgoing + overlay).
  final double incomingAlpha;

  /// Alpha of a solid [overlayRgb] layer over the outgoing stage,
  /// under the incoming frame (fadeblack/white, crop-to-black).
  final double overlayAlpha;
  final int overlayRgb;

  /// Incoming frame scale about the stage centre (zoomin).
  final double incomingScale;

  /// Incoming frame offset as a fraction of stage width/height
  /// (slide primitives).
  final double incomingOffsetX;
  final double incomingOffsetY;

  /// Horizontal blur sigma as a fraction of stage width (hblur).
  final double blurSigmaFraction;

  /// Pixelize block size in stage pixels at a 320px-wide stage
  /// (1 = no pixelation); the widget scales it to stage size.
  final double pixelizeBlock;

  /// Saturation multiplier for the composited frame (fadegrays
  /// dip; 1 = full colour). Measured total-frame factor on a
  /// red->red synthetic (slice F); the widget applies it to the
  /// incoming layer, so the outgoing stage's own desaturation
  /// remains a labelled approximation.
  final double desaturationFactor;
}

double _clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

double _smoothstep(double t) {
  final x = _clamp01(t);
  return x * x * (3 - 2 * x);
}

/// Cosine window: 1 at [t] <= 0, 0 at [t] >= [width], smooth
/// `(1+cos(pi*t/width))/2` between.
double _cosWindow(double t, double width) {
  if (t <= 0) return 1;
  if (t >= width) return 0;
  return (1 + math.cos(math.pi * t / width)) / 2;
}

/// Measured fadeblack/fadewhite coefficients (slice F:
/// black->white and white->black synthetics sampled every
/// 0.05 of progress, linearly interpolated; the smoothstep
/// fits used before were off by up to 0.06). Incoming is 0
/// until p=0.25, then rises; outgoing is gone by p=0.2.
const _fadeIncomingTable = [
  0.0, 0.0, 0.0, 0.0, 0.0, 0.0, // p 0..0.25
  0.024, 0.072, 0.133, 0.205, 0.290, // 0.3..0.5 (0.35/0.45 interp.)
  0.376, 0.463, 0.552, 0.641, 0.713, // 0.55..0.75
  0.782, 0.837, 0.886, 0.941, 1.0, // 0.8..1
];
const _fadeOutgoingTable = [
  1.0, 0.782, 0.404, 0.065, 0.0, // p 0..0.2
  0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
  0.0, 0.0, 0.0, 0.0, 0.0,
];

double _tableAt(List<double> table, double p) {
  final pos = _clamp01(p) * (table.length - 1);
  final i = pos.floor().clamp(0, table.length - 2);
  final f = pos - i;
  return table[i] * (1 - f) + table[i + 1] * f;
}

double fadeThroughIncomingFactor(double p) => _tableAt(_fadeIncomingTable, p);

double fadeThroughOutgoingFactor(double p) => _tableAt(_fadeOutgoingTable, p);

/// Fadegrays total-frame saturation factor (slice F, red->red
/// synthetic every 0.05): desaturates fast to ~0.02 at p=0.2,
/// then re-saturates over the rest of the transition.
const _fadegraysTable = [
  1.0,
  0.79,
  0.44,
  0.14,
  0.02,
  0.05,
  0.09,
  0.13,
  0.20,
  0.26,
  0.34,
  0.42,
  0.50,
  0.59,
  0.67,
  0.74,
  0.79,
  0.84,
  0.89,
  0.94,
  1.0,
];

double fadegraysSaturationFactor(double p) => _tableAt(_fadegraysTable, p);

final _f32 = Float32List(1);
double _toFloat32(double v) {
  _f32[0] = v;
  return _f32[0];
}

/// FFmpeg xfade dissolve threshold for pixel ([x], [y]):
/// `fract(sin(x*12.9898 + y*78.233) * 43758.5453)` evaluated in
/// float32, exactly as the C filter does. Incoming shows where
/// threshold < progress. Size-independent (measured at
/// 32/64/128 widths).
double dissolveThreshold(int x, int y) {
  final dot = _toFloat32(
    _toFloat32(x * _toFloat32(12.9898)) + _toFloat32(y * _toFloat32(78.233)),
  );
  final product = _toFloat32(math.sin(dot) * _toFloat32(43758.5453));
  return product - product.floorToDouble();
}

/// Pixelize block size (stage px at 320px stage width) at
/// progress [p]: slice F coordinate-frame measurement gives
/// block = 0.0375 * width * sin^2(pi p) (128px frame: ~4.8px
/// at p=0.5, ~2.4px at p=0.25/0.75), scaling with frame width.
double pixelizeBlockSize(double p) {
  final s = math.sin(_clamp01(p) * math.pi);
  return math.max(1.0, 12 * s * s);
}

/// The transition sample for xfade primitive [name] at progress
/// [p] (0..1, linear xfade progress) and normalised stage
/// coordinates [u], [v] (0..1). [aspect] is stage width/height.
/// [pixelX]/[pixelY] are stage pixel coordinates (dissolve hash;
/// defaults derive from u/v at 320x180); [pixelWidth]/
/// [pixelHeight] enable xfade's pixel/size hard-edge convention.
/// [colourDistance] is the limited-range YUV Euclidean distance
/// (normalised by 255) between the two frames for the
/// `distance` primitive (widget passes 0.5: no outgoing pixels).
XfadePreviewSample xfadePreviewAt(
  String name,
  double p,
  double u,
  double v, {
  double aspect = 16 / 9,
  int? pixelX,
  int? pixelY,
  int? pixelWidth,
  int? pixelHeight,
  double colourDistance = 0.5,
}) {
  // FFmpeg xfade evaluates hard edges at uv = pixel/size (not
  // pixel centres): wipeleft at p=0.5 on 64px reveals columns
  // 33..63, wiperight 0..32 (slice F). When the caller knows
  // the mask size, hard-edge primitives use that convention.
  final hu = (pixelX != null && pixelWidth != null && pixelWidth > 0)
      ? pixelX / pixelWidth
      : u;
  final hv = (pixelY != null && pixelHeight != null && pixelHeight > 0)
      ? pixelY / pixelHeight
      : v;
  final progress = _clamp01(p);
  // Transition endpoints are exact: outgoing at p=0, incoming
  // at p=1, for every primitive (xfade hands over there).
  if (progress <= 0) return const XfadePreviewSample(incomingAlpha: 0);
  if (progress >= 1) return const XfadePreviewSample(incomingAlpha: 1);
  XfadePreviewSample alpha(double a) =>
      XfadePreviewSample(incomingAlpha: _clamp01(a));
  switch (name) {
    case 'fade':
      return alpha(progress);
    case 'fadeblack' || 'fadewhite':
      final incoming = fadeThroughIncomingFactor(progress);
      final outgoing = fadeThroughOutgoingFactor(progress);
      // Composite: incoming over (overlay over outgoing) must
      // give coefficients (outgoing, incoming, colour) =
      // (g, f, 1-f-g); solve overlay alpha b from
      // (1-f)(1-b) = g.
      final overlay =
          incoming >= 1 ? 0.0 : _clamp01(1 - outgoing / (1 - incoming));
      return XfadePreviewSample(
        incomingAlpha: incoming,
        overlayAlpha: overlay,
        overlayRgb: name == 'fadeblack' ? 0x000000 : 0xFFFFFF,
      );
    case 'fadegrays':
      // Alpha is a plain fade (measured); the desaturation dip
      // is carried as a saturation factor (slice F table).
      return XfadePreviewSample(
        incomingAlpha: progress,
        desaturationFactor: fadegraysSaturationFactor(progress),
      );
    case 'dissolve':
      final x = pixelX ?? (u * 320).floor();
      final y = pixelY ?? (v * 180).floor();
      return alpha(dissolveThreshold(x, y) < progress ? 1 : 0);
    case 'pixelize':
      return XfadePreviewSample(
        incomingAlpha: progress,
        pixelizeBlock: pixelizeBlockSize(progress),
      );
    case 'hblur':
      return XfadePreviewSample(
        incomingAlpha: progress,
        // Slice F coordinate-frame fit: effective Gaussian
        // sigma = 0.31 * width * sin^2(pi p).
        blurSigmaFraction:
            0.31 * math.sin(progress * math.pi) * math.sin(progress * math.pi),
      );
    case 'wipeleft':
      return alpha(hu > 1 - progress ? 1 : 0);
    case 'wiperight':
      return alpha(hu <= progress ? 1 : 0);
    case 'wipeup':
      return alpha(hv > 1 - progress ? 1 : 0);
    case 'wipedown':
      return alpha(hv <= progress ? 1 : 0);
    case 'slideleft':
      return XfadePreviewSample(
        incomingAlpha: u > 1 - progress ? 1 : 0,
        incomingOffsetX: 1 - progress,
      );
    case 'slideright':
      return XfadePreviewSample(
        incomingAlpha: u < progress ? 1 : 0,
        incomingOffsetX: -(1 - progress),
      );
    case 'slideup':
      return XfadePreviewSample(
        incomingAlpha: v > 1 - progress ? 1 : 0,
        incomingOffsetY: 1 - progress,
      );
    case 'slidedown':
      return XfadePreviewSample(
        incomingAlpha: v < progress ? 1 : 0,
        incomingOffsetY: -(1 - progress),
      );
    case 'smoothleft':
      return alpha(_cosWindow((1 - u) - (2 * progress - 1), 1));
    case 'smoothright':
      return alpha(_cosWindow(u - (2 * progress - 1), 1));
    case 'smoothup':
      return alpha(_cosWindow((1 - v) - (2 * progress - 1), 1));
    case 'smoothdown':
      return alpha(_cosWindow(v - (2 * progress - 1), 1));
    case 'vertopen':
      return alpha(_cosWindow((u - 0.5).abs() - (progress - 0.5), 0.5));
    case 'vertclose':
      return alpha(
        1 - _cosWindow((u - 0.5).abs() - (0.5 - progress), 0.5),
      );
    case 'horzopen':
      return alpha(_cosWindow((v - 0.5).abs() - (progress - 0.5), 0.5));
    case 'horzclose':
      return alpha(
        1 - _cosWindow((v - 0.5).abs() - (0.5 - progress), 0.5),
      );
    case 'circleopen' || 'circleclose':
      // Measured alpha lags linear progress; remap first.
      final q = name == 'circleopen'
          ? _clamp01((progress - 0.16) / 0.68)
          : _clamp01((0.84 - progress) / 0.68);
      final dx = (u - 0.5) * aspect;
      final dy = v - 0.5;
      final diag = math.sqrt(aspect * aspect + 1);
      final d = math.sqrt(dx * dx + dy * dy) / diag;
      final open = _cosWindow(d - (q - 0.5), 0.5);
      return alpha(name == 'circleopen' ? open : 1 - open);
    case 'circlecrop' || 'rectcrop':
      // First half: outgoing cropped over black (overlay black
      // outside the crop). Second half: incoming cropped over
      // black (full black overlay, incoming alpha inside crop).
      final t = (2 * progress - 1).abs();
      final inside = name == 'rectcrop'
          ? (u - 0.5).abs() < t / 2 && (v - 0.5).abs() < t / 2
          : () {
              final dx = (u - 0.5) * aspect;
              final dy = v - 0.5;
              final radius = t * t * 0.5;
              return math.sqrt(dx * dx + dy * dy) < radius;
            }();
      if (progress < 0.5) {
        return XfadePreviewSample(
          incomingAlpha: 0,
          overlayAlpha: inside ? 0 : 1,
        );
      }
      return XfadePreviewSample(
        incomingAlpha: inside ? 1 : 0,
        overlayAlpha: 1,
      );
    case 'diagtl' || 'diagtr' || 'diagbl' || 'diagbr':
      // Distance to the revealed corner, normalised by the
      // diagonal; cosine window with remapped progress (fitted
      // to FFmpeg alpha maps: mean diff ~6/255).
      final (cx, cy) = switch (name) {
        'diagtl' => (1.0, 1.0),
        'diagtr' => (0.0, 1.0),
        'diagbl' => (1.0, 0.0),
        _ => (0.0, 0.0),
      };
      final d = math.sqrt(
            (u - cx) * (u - cx) + (v - cy) * (v - cy),
          ) /
          math.sqrt(2);
      final q = _clamp01((progress - 0.3) / 0.55);
      return alpha(_cosWindow(d - (q - 0.5), 0.85));
    case 'radial':
      // Angular sweep clockwise from the top, cosine-soft edge,
      // remapped progress (measured mean alpha lags p).
      final angle = math.atan2((u - 0.5) * aspect, -(v - 0.5));
      final a = (angle < 0 ? angle + 2 * math.pi : angle) / (2 * math.pi);
      final q = _clamp01((progress - 0.12) / 0.8);
      return alpha(_cosWindow(a - q + 0.14, 0.167));
    case 'squeezeh':
      return alpha(hv < progress / 2 || hv > 1 - progress / 2 ? 1 : 0);
    case 'squeezev':
      return alpha(hu < progress / 2 || hu > 1 - progress / 2 ? 1 : 0);
    case 'zoomin':
      // Measured: outgoing only for the first half, then the
      // incoming frame zooms/fades in.
      if (progress <= 0.5) return alpha(0);
      // Slice F: alpha = smoothstep((p-0.5)/0.5) (p=0.6 ->
      // 0.104, 0.75 -> 0.5, 0.9 -> 0.896 measured) and the
      // incoming scale is 1/(2p-1) (2x at p=0.75 on a
      // coordinate frame), capped for the widget.
      return XfadePreviewSample(
        incomingAlpha: _smoothstep((progress - 0.5) / 0.5),
        incomingScale: math.min(8.0, 1 / (2 * progress - 1)),
      );
    case 'hlslice' || 'hrslice' || 'vuslice' || 'vdslice':
      // Slice F exact alpha geometry: 10 strips; strip k
      // coverage c = clamp(0.5 + 0.5*sin((k + 15p - 12)*pi/4))
      // (measured coverage table at 320px, p=0.1..0.9; the
      // k+15p invariant holds across the table). hlslice strips
      // reveal from their left edge, rightmost strip first;
      // hrslice mirrors (leftmost first, from the right edge);
      // vuslice/vdslice are the vertical twins. The incoming
      // content's within-strip sampling offset is not
      // reproduced over the stage (labelled).
      final horizontal = name == 'hlslice' || name == 'hrslice';
      // hrslice/vdslice are exact pixel mirrors of
      // hlslice/vuslice (measured), so evaluate the same
      // strip model at the mirrored coordinate.
      final mirrored = name == 'hrslice' || name == 'vdslice';
      final size = horizontal ? pixelWidth : pixelHeight;
      var coord = horizontal ? hu : hv;
      if (mirrored) {
        coord = 1 - coord - (size != null && size > 0 ? 1 / size : 0);
      }
      final strip = math.min(9, math.max(0, (coord * 10).floor()));
      final within = coord * 10 - strip;
      final k = strip;
      final coverage = _clamp01(
        0.5 +
            0.5 *
                math.sin(
                  (k + 15 * progress - 12).clamp(-2.0, 2.0) * math.pi / 4,
                ),
      );
      return alpha(within < coverage ? 1 : 0);
    case 'distance':
      // Slice F exact model: alpha = p until p exceeds
      // 1 - d, then 1, where d is the limited-range YUV
      // Euclidean colour distance / 255 (verified on 9 colour
      // pairs: black->white d=0.859 switches at p~0.14,
      // red->blue d=0.794 at ~0.21, grey128->192 d=0.216 at
      // ~0.78; alpha before the switch is exactly p).
      return alpha(progress > 1 - colourDistance ? 1 : progress);
    default:
      // Unknown primitive: plain fade, never a wrong shape.
      return alpha(progress);
  }
}

/// True when [name] is a primitive [xfadePreviewAt] models with
/// shaped geometry (not the plain-fade default).
bool xfadePreviewIsShaped(String name) => const {
      'fadeblack',
      'fadewhite',
      'dissolve',
      'pixelize',
      'hblur',
      'wipeleft',
      'wiperight',
      'wipeup',
      'wipedown',
      'slideleft',
      'slideright',
      'slideup',
      'slidedown',
      'smoothleft',
      'smoothright',
      'smoothup',
      'smoothdown',
      'vertopen',
      'vertclose',
      'horzopen',
      'horzclose',
      'circleopen',
      'circleclose',
      'circlecrop',
      'rectcrop',
      'diagtl',
      'diagtr',
      'diagbl',
      'diagbr',
      'radial',
      'squeezeh',
      'squeezev',
      'zoomin',
      'hlslice',
      'hrslice',
      'vuslice',
      'vdslice',
      'distance',
    }.contains(name);
