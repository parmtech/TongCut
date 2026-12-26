/// Stabilization model: own transform-based two-pass design + FFmpeg
/// `deshake` fallback.
///
/// ## Why not vidstab?
/// FFmpeg's `vidstabdetect`/`vidstabtransform` wrap libvidstab, which
/// is **GPL-licensed**. TongCut must not ship or depend on it (same
/// exclusion class as x264-as-GPL / libfdk-aac in earlier slices), so
/// no builder in this package ever emits a vidstab filter — a test
/// pins that. The two supported routes are:
///
/// 1. **Own transform-based stabilization (primary).**
///    Pass 1 (platform layer, NOT in this package): estimate the
///    inter-frame similarity transform for each frame — e.g. feature
///    detection + matching + RANSAC similarity fit (OpenCV is
///    Apache-2.0; a hand-rolled block matcher is also possible).
///    That produces a list of [FrameMotion] deltas.
///    Pass 2 (this package): integrate deltas into a camera path,
///    smooth the path over [StabilizationSettings.smoothingWindow],
///    and derive a per-frame correction transform
///    (`correction = strength * (smoothedPath - actualPath)`).
///    The correction is applied by shifting/rotating the frame inside
///    a slightly zoomed crop window ([StabilizationPlan]), rendered
///    either by the GPU preview or by the FFmpeg
///    rotate+crop+scale chain from
///    [StabilizationPlan.ffmpegFilterChain]. This is the same
///    mathematical shape as vidstab (path smoothing + crop
///    compensation) with none of its code.
///
/// 2. **FFmpeg `deshake` (fallback / quick mode).** A single-pass
///    block-matching filter in core libavfilter (LGPL). No analysis
///    pass, no rotation compensation, quality below the two-pass
///    route, but zero platform CV code. See [DeshakeSettings].
///
/// NOT RUN / not claimed: real CV motion estimation and stabilization
/// quality on device footage. This package is verified on synthetic
/// motion paths (unit tests) and a synthetic shaky testsrc clip
/// (tool/ffmpeg_smoke.dart) only.
library;

import 'dart:math' as math;

import 'ffmpeg_expr.dart';
import 'geometry.dart';

/// Reference to a clip segment a platform motion estimator should
/// analyse. Opaque to this package; the platform layer resolves [path].
class ClipRef {
  const ClipRef({
    required this.path,
    required this.start,
    required this.duration,
    required this.fps,
    required this.width,
    required this.height,
  });

  final String path;
  final Duration start;
  final Duration duration;
  final double fps;
  final int width;
  final int height;
}

/// Pass-1 interface implemented by the platform layer (feature
/// detection/matching). Implementations must return one [FrameMotion]
/// per frame, in time order, deltas relative to the previous frame.
/// The first frame's delta is conventionally zero.
///
/// Licensing note for implementers: OpenCV (Apache-2.0) is fine;
/// libvidstab (GPL) is not, and neither is any GPL feature tracker.
abstract class InterFrameMotionEstimator {
  Future<List<FrameMotion>> estimate(ClipRef clip);
}

/// Motion of one frame relative to the previous frame, in source
/// pixels / radians. Positive [dx] means scene content moved right
/// (camera panned left); the correction shifts content back.
class FrameMotion {
  const FrameMotion({
    required this.time,
    this.dx = 0,
    this.dy = 0,
    this.dRotationRad = 0,
    this.dLogScale = 0,
  });

  final Duration time;
  final double dx;
  final double dy;
  final double dRotationRad;

  /// Log of the scale ratio vs the previous frame (0 = same scale).
  /// Log space so integration is addition and zoom-in/out are symmetric.
  final double dLogScale;

  Map<String, Object?> toJson() => {
        'timeMicros': time.inMicroseconds,
        'dx': dx,
        'dy': dy,
        'dRotationRad': dRotationRad,
        'dLogScale': dLogScale,
      };

  static FrameMotion fromJson(Map<String, Object?> json) => FrameMotion(
        time: Duration(microseconds: json['timeMicros']! as int),
        dx: (json['dx']! as num).toDouble(),
        dy: (json['dy']! as num).toDouble(),
        dRotationRad: (json['dRotationRad']! as num).toDouble(),
        dLogScale: (json['dLogScale']! as num).toDouble(),
      );
}

/// How the camera path is smoothed.
enum SmoothingKernel {
  /// Gaussian-weighted average over the window; smoother result,
  /// standard choice for stabilization.
  gaussian,

  /// Flat moving average; cheaper, can leave visible "steps" at
  /// window edges on fast pans.
  movingAverage,
}

/// What fills the frame where correction would expose a border, when
/// crop/zoom compensation is not (fully) applied.
enum EdgeFill {
  /// Zoom/crop in so no border is ever exposed (default). Costs
  /// resolution / field of view; see maxZoom.
  cropZoom,

  /// Mirror-extend edge pixels (FFmpeg deshake `edge=mirror`).
  /// Cheap, can look smeared on strong correction.
  mirror,

  /// Extrude edge pixel values (`edge=clamp`).
  clamp,

  /// Black/blank (`edge=blank`). Only sensible for tiny corrections.
  blank,

  /// Leave original pixels (`edge=original`); border shows the
  /// uncorrected frame edge — visibly shaky rim.
  original,
}

/// User-facing stabilization settings (own two-pass route).
class StabilizationSettings {
  const StabilizationSettings({
    this.smoothingWindow = const Duration(seconds: 1),
    this.strength = 1,
    this.maxZoom = 1.15,
    this.kernel = SmoothingKernel.gaussian,
    this.compensateRotation = true,
    this.compensateScale = false,
    this.edgeFill = EdgeFill.cropZoom,
  });
  // Range checks live in validate() (called by planStabilization),
  // not constructor asserts, so invalid settings fail identically
  // in release builds.

  /// Full width of the smoothing window. Longer = smoother, more lag
  /// on intentional pans and more crop needed. ~0.5–2 s typical;
  /// must be > 0. A window longer than the clip smooths toward the
  /// clip's mean path (near tripod-lock for short clips).
  final Duration smoothingWindow;

  /// 0 = no correction, 1 = full correction to the smoothed path.
  /// Values < 1 keep some natural camera movement.
  final double strength;

  /// Maximum crop/zoom compensation factor (1.15 = up to 15% zoom,
  /// ~13% of width/height cropped away). If the correction needs
  /// more, the plan reports residual border instead of silently
  /// zooming further.
  final double maxZoom;

  final SmoothingKernel kernel;
  final bool compensateRotation;

  /// Scale (zoom-breathing) compensation is off by default: per-frame
  /// scale correction interacts with crop zoom and can look like
  /// pumping when the estimator's scale estimate is noisy.
  final bool compensateScale;

  final EdgeFill edgeFill;

  void validate() {
    if (smoothingWindow <= Duration.zero) {
      throw ArgumentError('smoothingWindow must be > 0');
    }
    if (strength < 0 || strength > 1) {
      throw ArgumentError.value(strength, 'strength', 'must be in [0, 1]');
    }
    if (maxZoom < 1 || maxZoom > 2) {
      throw ArgumentError.value(maxZoom, 'maxZoom', 'must be in [1, 2]');
    }
  }

  Map<String, Object?> toJson() => {
        'smoothingWindowMicros': smoothingWindow.inMicroseconds,
        'strength': strength,
        'maxZoom': maxZoom,
        'kernel': kernel.name,
        'compensateRotation': compensateRotation,
        'compensateScale': compensateScale,
        'edgeFill': edgeFill.name,
      };

  static StabilizationSettings fromJson(Map<String, Object?> json) =>
      StabilizationSettings(
        smoothingWindow:
            Duration(microseconds: json['smoothingWindowMicros']! as int),
        strength: (json['strength']! as num).toDouble(),
        maxZoom: (json['maxZoom']! as num).toDouble(),
        kernel: SmoothingKernel.values.byName(json['kernel']! as String),
        compensateRotation: json['compensateRotation']! as bool,
        compensateScale: json['compensateScale']! as bool,
        edgeFill: EdgeFill.values.byName(json['edgeFill']! as String),
      );
}

/// Correction for one frame: shift content by ([dx], [dy]) output
/// pixels and rotate by [rotationRad], inside the plan's zoomed crop.
class FrameCorrection {
  const FrameCorrection({
    required this.time,
    required this.dx,
    required this.dy,
    required this.rotationRad,
    required this.logScale,
  });

  final Duration time;
  final double dx;
  final double dy;
  final double rotationRad;
  final double logScale;

  SimilarityTransform get transform => SimilarityTransform(
        translation: Vec2(dx, dy),
        scale: math.exp(logScale),
        rotationRad: rotationRad,
      );
}

/// Result of pass 2: per-frame corrections + the crop/zoom needed to
/// hide the borders they would expose.
class StabilizationPlan {
  StabilizationPlan._({
    required this.corrections,
    required this.frameWidth,
    required this.frameHeight,
    required this.requiredZoom,
    required this.appliedZoom,
    required this.maxCorrectionPx,
    required this.warnings,
  });

  final List<FrameCorrection> corrections;
  final int frameWidth;
  final int frameHeight;

  /// Zoom that would fully hide every correction border.
  final double requiredZoom;

  /// Zoom actually applied: min(required, settings.maxZoom); 1 when
  /// edgeFill is not cropZoom (borders filled, not cropped away).
  final double appliedZoom;

  /// Largest |correction| translation over the clip, in pixels.
  final double maxCorrectionPx;

  /// Honest, user-presentable caveats for this specific plan
  /// (residual border, extreme shake, degenerate input, ...).
  final List<String> warnings;

  bool get hasResidualBorder => requiredZoom > appliedZoom + 1e-9;

  /// Crop window size (even dimensions, as most codecs require).
  int get cropWidth => _even(frameWidth / appliedZoom);
  int get cropHeight => _even(frameHeight / appliedZoom);

  static int _even(double value) {
    final rounded = value.round();
    return rounded.isEven ? rounded : rounded - 1;
  }

  /// Top-left of the crop window for [correction], in source pixels,
  /// clamped inside the frame. Shifting content by +dx is equivalent
  /// to moving the crop window by -dx/appliedZoom; when the required
  /// window position falls outside the frame (residual border case)
  /// it is clamped, which means that frame's correction is only
  /// partially applied — see [warnings].
  Vec2 cropOriginFor(FrameCorrection correction) {
    final maxX = (frameWidth - cropWidth).toDouble();
    final maxY = (frameHeight - cropHeight).toDouble();
    return Vec2(
      clampDouble(maxX / 2 - correction.dx / appliedZoom, 0, maxX),
      clampDouble(maxY / 2 - correction.dy / appliedZoom, 0, maxY),
    );
  }

  /// FFmpeg filter chain applying this plan:
  /// `rotate` (per-frame angle expression) → `crop` (per-frame x/y
  /// expressions inside the zoomed window) → `scale` back to frame
  /// size. Expressions are piecewise-linear in `t`, decimated to
  /// [maxExpressionPoints] knots.
  ///
  /// Sign convention: FFmpeg `rotate=a` rotates content by `a`
  /// radians counter-clockwise in mathematical orientation; with the
  /// y-down screen convention used here the emitted angle is the
  /// negation of [FrameCorrection.rotationRad]. Translation is
  /// realized by the crop window (see [cropOriginFor]), not by a
  /// separate shift, so no border is exposed when zoom suffices.
  String ffmpegFilterChain({int maxExpressionPoints = 240}) {
    if (corrections.isEmpty) {
      throw StateError('cannot build a filter chain for an empty plan');
    }
    List<TimeValue> series(double Function(FrameCorrection) pick) =>
        decimateTimeValues(
          [
            for (final c in corrections)
              TimeValue(c.time.inMicroseconds / 1e6, pick(c)),
          ],
          maxExpressionPoints,
        );

    final parts = <String>[];
    final anyRotation = corrections.any((c) => c.rotationRad.abs() > 1e-6);
    if (anyRotation) {
      final angleExpr = piecewiseLinearExpr(series((c) => -c.rotationRad));
      parts.add(
        'rotate=angle=${quoteExpr(angleExpr)}:ow=iw:oh=ih:c=black',
      );
    }
    final xExpr = piecewiseLinearExpr(
      series((c) => cropOriginFor(c).x),
    );
    final yExpr = piecewiseLinearExpr(
      series((c) => cropOriginFor(c).y),
    );
    parts.add(
      'crop=$cropWidth:$cropHeight:x=${quoteExpr(xExpr)}:y=${quoteExpr(yExpr)}',
    );
    if (cropWidth != frameWidth || cropHeight != frameHeight) {
      parts.add('scale=$frameWidth:$frameHeight');
    }
    return parts.join(',');
  }

  Map<String, Object?> summaryJson() => {
        'frames': corrections.length,
        'frameWidth': frameWidth,
        'frameHeight': frameHeight,
        'requiredZoom': requiredZoom,
        'appliedZoom': appliedZoom,
        'maxCorrectionPx': maxCorrectionPx,
        'cropWidth': cropWidth,
        'cropHeight': cropHeight,
        'hasResidualBorder': hasResidualBorder,
        'warnings': warnings,
      };
}

/// Pass 2: builds a [StabilizationPlan] from pass-1 [motions].
///
/// Algorithm:
/// 1. Integrate deltas into the cumulative camera path
///    (x, y, rotation, logScale per frame).
/// 2. Smooth each path component over the settings window
///    (Gaussian σ = window/4, truncated at ±window/2, renormalized at
///    clip edges; or flat moving average).
/// 3. Correction per frame = strength · (smoothed − actual).
/// 4. Zoom compensation: the largest border fraction any correction
///    would expose determines [StabilizationPlan.requiredZoom].
///    Translation border fraction is |d|/dimension; rotation border
///    fraction is approximated as |sin θ| · diag / (2·min(W,H)),
///    the corner inset of a rotated frame. Zoom z hides a border
///    fraction of (1 − 1/z)/2 on each side.
StabilizationPlan planStabilization({
  required List<FrameMotion> motions,
  required int frameWidth,
  required int frameHeight,
  StabilizationSettings settings = const StabilizationSettings(),
}) {
  settings.validate();
  if (frameWidth <= 0 || frameHeight <= 0) {
    throw ArgumentError('frame dimensions must be positive');
  }
  if (motions.isEmpty) {
    throw ArgumentError('motions must not be empty');
  }
  for (var i = 1; i < motions.length; i++) {
    if (motions[i].time <= motions[i - 1].time) {
      throw ArgumentError('motions must have strictly increasing times');
    }
  }

  final warnings = <String>[];
  if (motions.length == 1) {
    warnings.add(
      'Single frame: nothing to stabilize; correction is identity.',
    );
  }

  // 1. Cumulative path.
  final n = motions.length;
  final pathX = List<double>.filled(n, 0);
  final pathY = List<double>.filled(n, 0);
  final pathRot = List<double>.filled(n, 0);
  final pathScale = List<double>.filled(n, 0);
  for (var i = 1; i < n; i++) {
    pathX[i] = pathX[i - 1] + motions[i].dx;
    pathY[i] = pathY[i - 1] + motions[i].dy;
    pathRot[i] = pathRot[i - 1] + motions[i].dRotationRad;
    pathScale[i] = pathScale[i - 1] + motions[i].dLogScale;
  }

  // 2. Smooth.
  final timesSec = [
    for (final m in motions) m.time.inMicroseconds / 1e6,
  ];
  List<double> smooth(List<double> values) => _smoothSeries(
        timesSec,
        values,
        settings.smoothingWindow.inMicroseconds / 1e6,
        settings.kernel,
      );
  final smoothX = smooth(pathX);
  final smoothY = smooth(pathY);
  final smoothRot = smooth(pathRot);
  final smoothScale = smooth(pathScale);

  // 3. Corrections.
  final corrections = <FrameCorrection>[];
  var maxCorrectionPx = 0.0;
  var maxBorderFraction = 0.0;
  final diag = math.sqrt(
    (frameWidth * frameWidth + frameHeight * frameHeight).toDouble(),
  );
  final minDim = math.min(frameWidth, frameHeight).toDouble();
  for (var i = 0; i < n; i++) {
    final dx = settings.strength * (smoothX[i] - pathX[i]);
    final dy = settings.strength * (smoothY[i] - pathY[i]);
    final rot = settings.compensateRotation
        ? settings.strength * (smoothRot[i] - pathRot[i])
        : 0.0;
    final logScale = settings.compensateScale
        ? settings.strength * (smoothScale[i] - pathScale[i])
        : 0.0;
    corrections.add(
      FrameCorrection(
        time: motions[i].time,
        dx: dx,
        dy: dy,
        rotationRad: rot,
        logScale: logScale,
      ),
    );
    maxCorrectionPx = math.max(maxCorrectionPx, math.sqrt(dx * dx + dy * dy));
    final border = math.max(
      math.max(dx.abs() / frameWidth, dy.abs() / frameHeight),
      math.sin(rot).abs() * diag / (2 * minDim),
    );
    maxBorderFraction = math.max(maxBorderFraction, border);
  }

  // 4. Zoom compensation.
  final requiredZoom = maxBorderFraction >= 0.5
      ? double.infinity
      : 1 / (1 - 2 * maxBorderFraction);
  final appliedZoom = settings.edgeFill == EdgeFill.cropZoom
      ? math.min(requiredZoom, settings.maxZoom)
      : 1.0;

  if (requiredZoom.isInfinite || requiredZoom > 1.5) {
    warnings.add(
      'Extreme shake: full correction would need '
      '${requiredZoom.isInfinite ? 'unbounded' : '${((requiredZoom - 1) * 100).toStringAsFixed(0)}%'} '
      'zoom. Consider a shorter smoothing window or lower strength.',
    );
  }
  if (settings.edgeFill == EdgeFill.cropZoom &&
      requiredZoom > appliedZoom + 1e-9) {
    warnings.add(
      'Correction exceeds the ${(settings.maxZoom * 100 - 100).toStringAsFixed(0)}% '
      'zoom cap: borders would show on the strongest frames, so those '
      'frames are only partially corrected (crop window clamped). '
      'Raise maxZoom, lower strength, or shorten the window.',
    );
  }
  if (settings.edgeFill != EdgeFill.cropZoom && maxBorderFraction > 0.005) {
    warnings.add(
      'Edge fill "${settings.edgeFill.name}" will be visible where '
      'correction exposes a border (up to '
      '${(maxBorderFraction * 100).toStringAsFixed(1)}% of frame size).',
    );
  }
  if (settings.strength == 0) {
    warnings.add('Strength is 0: plan is a no-op.');
  }

  return StabilizationPlan._(
    corrections: corrections,
    frameWidth: frameWidth,
    frameHeight: frameHeight,
    requiredZoom: requiredZoom,
    appliedZoom: appliedZoom,
    maxCorrectionPx: maxCorrectionPx,
    warnings: warnings,
  );
}

List<double> _smoothSeries(
  List<double> timesSec,
  List<double> values,
  double windowSec,
  SmoothingKernel kernel,
) {
  final n = values.length;
  final half = windowSec / 2;
  final sigma = windowSec / 4;
  final result = List<double>.filled(n, 0);
  // Two-pointer window bounds; O(n · windowFrames) inner sum is fine
  // for clip-length paths (thousands of frames) in the model layer.
  var lo = 0;
  var hi = 0;
  for (var i = 0; i < n; i++) {
    while (lo < n && timesSec[lo] < timesSec[i] - half) {
      lo++;
    }
    if (hi < lo) hi = lo;
    while (hi < n && timesSec[hi] <= timesSec[i] + half) {
      hi++;
    }
    var weightSum = 0.0;
    var valueSum = 0.0;
    for (var j = lo; j < hi; j++) {
      final dt = timesSec[j] - timesSec[i];
      final weight = kernel == SmoothingKernel.gaussian
          ? math.exp(-(dt * dt) / (2 * sigma * sigma))
          : 1.0;
      weightSum += weight;
      valueSum += weight * values[j];
    }
    result[i] = weightSum == 0 ? values[i] : valueSum / weightSum;
  }
  return result;
}

/// Settings for FFmpeg's single-pass `deshake` filter (fallback route).
///
/// Option ranges are FFmpeg's (verified via `ffmpeg -h filter=deshake`
/// on FFmpeg 9.1): rx/ry 0–64, blocksize 4–128, contrast 1–255.
class DeshakeSettings {
  const DeshakeSettings({
    this.searchRadiusX = 16,
    this.searchRadiusY = 16,
    this.edgeFill = EdgeFill.mirror,
    this.blockSize = 8,
    this.contrastThreshold = 125,
    this.exhaustiveSearch = true,
    this.searchRect,
  });

  /// Max inter-frame shift (px) the block matcher can find. Shake
  /// faster than this per frame is not corrected. Larger = slower.
  final int searchRadiusX;
  final int searchRadiusY;

  /// deshake has no crop/zoom mode; [EdgeFill.cropZoom] is rejected
  /// here — pair deshake with an explicit crop+scale if zoom
  /// compensation is wanted, or use the two-pass plan.
  final EdgeFill edgeFill;

  final int blockSize;
  final int contrastThreshold;

  /// true = `search=exhaustive` (better, slower),
  /// false = `search=less`.
  final bool exhaustiveSearch;

  /// Optional rectangular search area (x, y, w, h) in pixels;
  /// null = whole frame.
  final ({int x, int y, int w, int h})? searchRect;

  /// Light handheld shake, faster. Search radii must be
  /// multiples of 16 — FFmpeg's deshake rejects other values at
  /// filter init ("rx must be a multiple of 16", measured on
  /// FFmpeg 9.1), so light differs by search strategy/block size,
  /// not radius.
  static const DeshakeSettings light = DeshakeSettings(
    searchRadiusX: 16,
    searchRadiusY: 16,
    blockSize: 16,
    exhaustiveSearch: false,
  );

  /// Strong shake: wider search, exhaustive.
  static const DeshakeSettings strong = DeshakeSettings(
    searchRadiusX: 32,
    searchRadiusY: 32,
    blockSize: 16,
  );

  void validate() {
    if (searchRadiusX < 0 || searchRadiusX > 64) {
      throw ArgumentError.value(searchRadiusX, 'searchRadiusX', '0..64');
    }
    if (searchRadiusY < 0 || searchRadiusY > 64) {
      throw ArgumentError.value(searchRadiusY, 'searchRadiusY', '0..64');
    }
    if (searchRadiusX % 16 != 0 || searchRadiusY % 16 != 0) {
      throw ArgumentError(
        'deshake search radii must be multiples of 16 '
        '(FFmpeg filter init rejects others), got '
        'rx=$searchRadiusX ry=$searchRadiusY',
      );
    }
    if (blockSize < 4 || blockSize > 128) {
      throw ArgumentError.value(blockSize, 'blockSize', '4..128');
    }
    if (contrastThreshold < 1 || contrastThreshold > 255) {
      throw ArgumentError.value(
          contrastThreshold, 'contrastThreshold', '1..255');
    }
    if (edgeFill == EdgeFill.cropZoom) {
      throw ArgumentError(
        'deshake has no crop/zoom edge mode; use mirror/clamp/blank/'
        'original, or the two-pass StabilizationPlan for crop/zoom',
      );
    }
    final rect = searchRect;
    if (rect != null &&
        (rect.w <= 0 || rect.h <= 0 || rect.x < 0 || rect.y < 0)) {
      throw ArgumentError('searchRect must have x,y >= 0 and w,h > 0');
    }
  }

  /// The `deshake=...` filter string.
  String ffmpegFilter() {
    validate();
    final parts = <String>[
      'rx=$searchRadiusX',
      'ry=$searchRadiusY',
      'edge=${edgeFill.name}',
      'blocksize=$blockSize',
      'contrast=$contrastThreshold',
      'search=${exhaustiveSearch ? 'exhaustive' : 'less'}',
    ];
    final rect = searchRect;
    if (rect != null) {
      parts
          .addAll(['x=${rect.x}', 'y=${rect.y}', 'w=${rect.w}', 'h=${rect.h}']);
    }
    return 'deshake=${parts.join(':')}';
  }

  /// JSON-safe form for the `.tongcut` project format (N4d app
  /// wiring stores this in clip properties). [searchRect] is not
  /// persisted: the app UI exposes whole-frame search only, and a
  /// stored rect would silently change meaning across export sizes.
  Map<String, Object?> toJson() => {
        'searchRadiusX': searchRadiusX,
        'searchRadiusY': searchRadiusY,
        'edgeFill': edgeFill.name,
        'blockSize': blockSize,
        'contrastThreshold': contrastThreshold,
        'exhaustiveSearch': exhaustiveSearch,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input
  /// (unknown edge fill, wrong types, out-of-range values) so a
  /// corrupt project fails closed instead of stabilizing wrongly.
  factory DeshakeSettings.fromJson(Map<String, Object?> json) {
    int intField(String key, int fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is! int) {
        throw FormatException('deshake.$key must be an int, got $value');
      }
      return value;
    }

    final edgeName = json['edgeFill'];
    final edge = EdgeFill.values.where((e) => e.name == edgeName).firstOrNull;
    if (edgeName != null && edge == null) {
      throw FormatException('unknown deshake edgeFill "$edgeName"');
    }
    final exhaustive = json['exhaustiveSearch'];
    if (exhaustive != null && exhaustive is! bool) {
      throw FormatException(
        'deshake.exhaustiveSearch must be a bool, got $exhaustive',
      );
    }
    final settings = DeshakeSettings(
      searchRadiusX: intField('searchRadiusX', 16),
      searchRadiusY: intField('searchRadiusY', 16),
      edgeFill: edge ?? EdgeFill.mirror,
      blockSize: intField('blockSize', 8),
      contrastThreshold: intField('contrastThreshold', 125),
      exhaustiveSearch: exhaustive as bool? ?? true,
    );
    try {
      settings.validate();
    } on ArgumentError catch (e) {
      throw FormatException('invalid deshake settings: ${e.message}');
    }
    return settings;
  }

  @override
  bool operator ==(Object other) =>
      other is DeshakeSettings &&
      other.searchRadiusX == searchRadiusX &&
      other.searchRadiusY == searchRadiusY &&
      other.edgeFill == edgeFill &&
      other.blockSize == blockSize &&
      other.contrastThreshold == contrastThreshold &&
      other.exhaustiveSearch == exhaustiveSearch &&
      other.searchRect == searchRect;

  @override
  int get hashCode => Object.hash(
        searchRadiusX,
        searchRadiusY,
        edgeFill,
        blockSize,
        contrastThreshold,
        exhaustiveSearch,
        searchRect,
      );

  /// Honest caveats to surface in UI for the deshake route.
  static const List<String> warnings = [
    'deshake is single-pass: it cannot look ahead, so correction lags '
        'and strong shake is only partly removed.',
    'deshake compensates translation only — rotational shake '
        '(rolling horizons) remains. Use the two-pass route for that.',
    'Shake faster than the search radius per frame is not corrected.',
    'Edge fill (mirror/clamp) can smear at frame borders; crop/zoom '
        'compensation needs the two-pass route or a manual crop.',
  ];
}
