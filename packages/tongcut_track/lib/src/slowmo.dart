/// Optical-flow slow-motion model on FFmpeg `minterpolate`
/// (motion-compensated frame interpolation, core libavfilter, LGPL).
///
/// Honest framing, surfaced in [OpticalFlowSettings.warnings] and the
/// README: minterpolate *synthesizes* in-between frames by block
/// motion estimation. It is not true high-frame-rate capture and it
/// is not a neural optical-flow model (no RIFE/FILM-class quality).
/// Occlusions, fast/non-rigid motion, transparency, and scene cuts
/// produce warping/ghosting artifacts, and it is one of the most
/// CPU-expensive filters in the chain — render-queue territory, not
/// realtime preview on most devices.
library;

import 'dart:math' as math;

import 'ffmpeg_expr.dart';

/// minterpolate `mi_mode`.
enum MotionInterpolationMode {
  /// Motion-compensated interpolation (the actual optical-flow-ish
  /// mode). Slowest, best quality.
  mci,

  /// Cross-blend neighbouring frames. Fast; ghosting on motion.
  blend,

  /// Duplicate frames (no synthesis). Fastest; judder — equivalent
  /// to plain frame-rate conversion, included for completeness.
  dup,
}

/// minterpolate `mc_mode` (motion compensation).
enum MotionCompensationMode { obmc, aobmc }

/// minterpolate `me_mode` (motion estimation direction).
enum MotionEstimationMode { bidir, bilat }

/// minterpolate `me` (block search algorithm).
enum MotionEstimationMethod {
  esa,
  tss,
  tdls,
  ntss,
  fss,
  ds,
  hexbs,
  epzs,
  umh,
}

/// minterpolate `scd` (scene-change detection). With detection on,
/// frames are not interpolated across a cut (which would smear two
/// shots together); the cut frame is duplicated/blended instead.
enum SceneChangeDetection { none, fdiff }

/// Settings for optical-flow slow motion / frame-rate upconversion.
class OpticalFlowSettings {
  const OpticalFlowSettings({
    this.mode = MotionInterpolationMode.mci,
    this.compensation = MotionCompensationMode.obmc,
    this.estimationMode = MotionEstimationMode.bilat,
    this.estimationMethod = MotionEstimationMethod.epzs,
    this.macroblockSize = 16,
    this.searchParam = 32,
    this.variableSizeBlockCompensation = false,
    this.sceneChangeDetection = SceneChangeDetection.fdiff,
    this.sceneChangeThreshold = 10,
  });
  // Range checks live in validate() (called by the filter builders),
  // not constructor asserts, so invalid settings fail identically
  // in release builds.

  final MotionInterpolationMode mode;
  final MotionCompensationMode compensation;
  final MotionEstimationMode estimationMode;
  final MotionEstimationMethod estimationMethod;

  /// `mb_size` 4–16. Smaller blocks track finer motion, cost more,
  /// and can look noisier on flat areas.
  final int macroblockSize;

  /// `search_param` ≥ 4: motion search range. Larger finds faster
  /// motion, costs roughly quadratically more.
  final int searchParam;

  /// `vsbmc`: variable-size block motion compensation.
  final bool variableSizeBlockCompensation;

  final SceneChangeDetection sceneChangeDetection;

  /// `scd_threshold` 0–100 (frame-difference percentage).
  final double sceneChangeThreshold;

  /// Best quality, slowest: adaptive OBMC, bidirectional estimation,
  /// exhaustive-ish search, small blocks, wide search.
  static const OpticalFlowSettings quality = OpticalFlowSettings(
    compensation: MotionCompensationMode.aobmc,
    estimationMode: MotionEstimationMode.bidir,
    estimationMethod: MotionEstimationMethod.umh,
    macroblockSize: 8,
    searchParam: 64,
    variableSizeBlockCompensation: true,
  );

  /// FFmpeg defaults; the sane middle.
  static const OpticalFlowSettings balanced = OpticalFlowSettings();

  /// Preview/proxy grade: blend mode, no motion estimation.
  static const OpticalFlowSettings fast = OpticalFlowSettings(
    mode: MotionInterpolationMode.blend,
  );

  void validate() {
    if (macroblockSize < 4 || macroblockSize > 16) {
      throw ArgumentError.value(macroblockSize, 'macroblockSize', '4..16');
    }
    if (searchParam < 4) {
      throw ArgumentError.value(searchParam, 'searchParam', '>= 4');
    }
    if (sceneChangeThreshold < 0 || sceneChangeThreshold > 100) {
      throw ArgumentError.value(
        sceneChangeThreshold,
        'sceneChangeThreshold',
        '0..100',
      );
    }
  }

  /// `minterpolate=fps=<targetFps>:...` converting to [targetFps]
  /// without changing clip duration (frame-rate upconversion).
  ///
  /// Tail truncation (measured, FFmpeg 9.1, tool/ffmpeg_smoke.dart):
  /// bare minterpolate cannot synthesize past the last input frame,
  /// so 2 s of 15 fps converted to 60 fps yields 113 frames /
  /// 1.883 s, not 120 / 2.0 s. When [sourceFps] and [clipDuration]
  /// are supplied the chain is wrapped in clone-padding
  /// (`tpad=stop_mode=clone`, 2 source frames) + `trim` back to the
  /// clip duration, which measured exactly 120 frames / 2.000 s.
  /// Always pass them in production paths.
  String frameRateConversionFilter(
    double targetFps, {
    double? sourceFps,
    Duration? clipDuration,
  }) {
    validate();
    if (targetFps <= 0) {
      throw ArgumentError.value(targetFps, 'targetFps', 'must be > 0');
    }
    final parts = <String>[
      'fps=${fmtNum(targetFps)}',
      'mi_mode=${mode.name}',
    ];
    // mc/me options only apply to mci; emitting them for blend/dup is
    // harmless to FFmpeg but misleading in logs, so omit.
    if (mode == MotionInterpolationMode.mci) {
      parts.addAll([
        'mc_mode=${compensation.name}',
        'me_mode=${estimationMode.name}',
        'me=${estimationMethod.name}',
        'mb_size=$macroblockSize',
        'search_param=$searchParam',
        'vsbmc=${variableSizeBlockCompensation ? 1 : 0}',
      ]);
    }
    parts.add('scd=${sceneChangeDetection.name}');
    if (sceneChangeDetection == SceneChangeDetection.fdiff) {
      parts.add('scd_threshold=${fmtNum(sceneChangeThreshold)}');
    }
    final core = 'minterpolate=${parts.join(':')}';
    if (sourceFps == null && clipDuration == null) return core;
    if (sourceFps == null || clipDuration == null || sourceFps <= 0) {
      throw ArgumentError(
        'sourceFps (> 0) and clipDuration must be given together '
        'for tail-padding',
      );
    }
    return 'tpad=stop_mode=clone:stop_duration=${fmtNum(2 / sourceFps)},'
        '$core,'
        'trim=duration=${fmtNum(clipDuration.inMicroseconds / 1e6)},'
        'setpts=PTS-STARTPTS';
  }

  /// Slow-motion chain: stretch timestamps by [slowFactor]
  /// (`setpts`), then synthesize frames back up to [outputFps].
  ///
  /// [slowFactor] 4 = quarter speed. Must be > 1 for slow motion
  /// (values < 1 would be a speed-up, which needs frame dropping,
  /// not interpolation — rejected so callers route correctly).
  /// Audio is NOT handled here: pair with `atempo=1/slowFactor`
  /// (pitch-preserved) in the audio chain, noting atempo's own
  /// artifact limits at extreme factors.
  /// [sourceFps]/[clipDuration] enable the same clone-pad + trim
  /// tail fix as [frameRateConversionFilter] (bare chain measured
  /// 57 frames / 1.900 s for a 1 s 30 fps clip at 2x; padded chain
  /// measured exactly 60 / 2.000 s).
  String slowMotionFilterChain({
    required double slowFactor,
    required double outputFps,
    double? sourceFps,
    Duration? clipDuration,
  }) {
    if (slowFactor <= 1) {
      throw ArgumentError.value(
        slowFactor,
        'slowFactor',
        'must be > 1 for slow motion',
      );
    }
    if (sourceFps == null && clipDuration == null) {
      return 'setpts=${fmtNum(slowFactor)}*PTS,'
          '${frameRateConversionFilter(outputFps)}';
    }
    if (sourceFps == null || clipDuration == null || sourceFps <= 0) {
      throw ArgumentError(
        'sourceFps (> 0) and clipDuration must be given together '
        'for tail-padding',
      );
    }
    final outDurationSec = clipDuration.inMicroseconds / 1e6 * slowFactor;
    return 'tpad=stop_mode=clone:stop_duration=${fmtNum(2 / sourceFps)},'
        'setpts=${fmtNum(slowFactor)}*PTS,'
        '${frameRateConversionFilter(outputFps)},'
        'trim=duration=${fmtNum(outDurationSec)},'
        'setpts=PTS-STARTPTS';
  }

  /// User-presentable honest warnings. UI must show these (or a
  /// faithful paraphrase) before a long optical-flow render.
  static const List<String> warnings = [
    'Optical-flow slow motion synthesizes frames that were never '
        'captured. It is not the same as shooting at a high frame rate.',
    'Fast motion, occlusions (objects passing in front of each '
        'other), water/fire/smoke, transparency and strobing lights '
        'can warp, tear or ghost in synthesized frames.',
    'Quality drops sharply beyond ~4x slowdown from 30 fps source; '
        'for hero slow motion, shoot 120/240 fps if the device can.',
    'This is one of the slowest renders in TongCut: expect many '
        'times realtime on phone-class CPUs. Use the render queue / '
        'proxy preview, not realtime playback.',
    'Scene cuts inside the clip are detected and not interpolated '
        'across; a missed cut will smear two shots together.',
  ];
}

/// Rough render-cost estimate for an optical-flow job. Deliberately
/// a relative model, not a wall-clock promise: device CPUs vary by
/// an order of magnitude and no device benchmark has been run.
class SlowMotionCostEstimate {
  const SlowMotionCostEstimate({
    required this.inputFrames,
    required this.outputFrames,
    required this.synthesizedFrames,
    required this.megapixelFrames,
    required this.relativeCost,
    required this.tier,
  });

  final int inputFrames;
  final int outputFrames;

  /// Frames minterpolate must synthesize (output − input, floored).
  final int synthesizedFrames;

  /// Synthesized megapixels — the dominant cost driver.
  final double megapixelFrames;

  /// Dimensionless relative cost vs balanced settings at 1080p30→120
  /// synthesis of the same duration (1.0 = that reference). Search
  /// range and block size scale it; blend/dup collapse it.
  final double relativeCost;

  /// 'light' | 'moderate' | 'heavy' | 'very-heavy' — for UI copy.
  final String tier;
}

/// Estimates cost of slowing a clip by [slowFactor] to [outputFps].
SlowMotionCostEstimate estimateSlowMotionCost({
  required Duration clipDuration,
  required double sourceFps,
  required double slowFactor,
  required double outputFps,
  required int frameWidth,
  required int frameHeight,
  OpticalFlowSettings settings = OpticalFlowSettings.balanced,
}) {
  if (sourceFps <= 0 || outputFps <= 0 || frameWidth <= 0 || frameHeight <= 0) {
    throw ArgumentError('fps and frame dimensions must be positive');
  }
  if (slowFactor <= 1) {
    throw ArgumentError.value(slowFactor, 'slowFactor', 'must be > 1');
  }
  final seconds = clipDuration.inMicroseconds / 1e6;
  final inputFrames = (seconds * sourceFps).round();
  final outputFrames = (seconds * slowFactor * outputFps).round();
  final synthesized = math.max(0, outputFrames - inputFrames);
  final megapixels = frameWidth * frameHeight / 1e6;
  final megapixelFrames = synthesized * megapixels;

  final modeFactor = switch (settings.mode) {
    MotionInterpolationMode.mci => 1.0,
    MotionInterpolationMode.blend => 0.05,
    MotionInterpolationMode.dup => 0.01,
  };
  // Search cost ~ area searched; block cost ~ blocks per frame.
  final searchFactor = math.pow(settings.searchParam / 32, 1.5).toDouble();
  final blockFactor = math.pow(16 / settings.macroblockSize, 1.5).toDouble();
  final referenceMegapixelFrames = seconds * (120 - 30) * (1920 * 1080 / 1e6);
  final relativeCost = referenceMegapixelFrames == 0
      ? 0.0
      : megapixelFrames *
          modeFactor *
          searchFactor *
          blockFactor /
          referenceMegapixelFrames;

  final tier = relativeCost < 0.25
      ? 'light'
      : relativeCost < 1
          ? 'moderate'
          : relativeCost < 4
              ? 'heavy'
              : 'very-heavy';

  return SlowMotionCostEstimate(
    inputFrames: inputFrames,
    outputFrames: outputFrames,
    synthesizedFrames: synthesized,
    megapixelFrames: megapixelFrames,
    relativeCost: relativeCost,
    tier: tier,
  );
}
