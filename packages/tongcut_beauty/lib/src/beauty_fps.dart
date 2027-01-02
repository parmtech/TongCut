/// Beauty frame-time statistics (slice C, blueprint 4.5).
///
/// The harness that produces these numbers lives in
/// `tool/beauty_fps_harness.dart` (synthetic, host) and
/// `apps/tongcut/integration_test/beauty_fps_test.dart`
/// (emulator/device, when run). Numbers are only ever reported
/// with their environment label: a synthetic host fps is NOT a
/// real-device real-time claim, and no threshold here turns a
/// measurement into a device proof.
library;

/// Summary of per-frame durations for one beauty workload.
class BeautyFpsStats {
  const BeautyFpsStats({
    required this.frames,
    required this.medianMs,
    required this.p95Ms,
    required this.meanMs,
    this.p99Ms = 0,
    this.minMs = 0,
    this.maxMs = 0,
    this.overBudget30 = 0,
  });

  final int frames;
  final double medianMs;
  final double p95Ms;
  final double meanMs;

  /// Slice I: tail + spread + jank count. [overBudget30] is
  /// frames slower than a 30 fps budget (33.3 ms) — the
  /// count a median hides. Still a measurement, not a
  /// device real-time claim.
  final double p99Ms;
  final double minMs;
  final double maxMs;
  final int overBudget30;

  /// Frames per second at the median frame time.
  double get medianFps => medianMs <= 0 ? 0 : 1000.0 / medianMs;

  /// Frames per second at the p95 frame time (the honest
  /// "sustained" figure; medians hide jank).
  double get p95Fps => p95Ms <= 0 ? 0 : 1000.0 / p95Ms;

  Map<String, Object?> toJson() => {
        'frames': frames,
        'medianMs': double.parse(medianMs.toStringAsFixed(3)),
        'p95Ms': double.parse(p95Ms.toStringAsFixed(3)),
        'meanMs': double.parse(meanMs.toStringAsFixed(3)),
        'medianFps': double.parse(medianFps.toStringAsFixed(2)),
        'p95Fps': double.parse(p95Fps.toStringAsFixed(2)),
        'p99Ms': double.parse(p99Ms.toStringAsFixed(3)),
        'minMs': double.parse(minMs.toStringAsFixed(3)),
        'maxMs': double.parse(maxMs.toStringAsFixed(3)),
        'overBudget30': overBudget30,
      };

  @override
  String toString() => 'frames=$frames median=${medianMs.toStringAsFixed(2)}ms '
      '(${medianFps.toStringAsFixed(1)}fps) '
      'p95=${p95Ms.toStringAsFixed(2)}ms '
      '(${p95Fps.toStringAsFixed(1)}fps) '
      'p99=${p99Ms.toStringAsFixed(2)}ms '
      'max=${maxMs.toStringAsFixed(2)}ms '
      'over30fps-budget=$overBudget30/$frames';
}

/// Computes stats from raw per-frame [durations]. Empty input is a
/// programming error, not a 0fps measurement.
BeautyFpsStats beautyFpsStats(List<Duration> durations) {
  if (durations.isEmpty) {
    throw ArgumentError('no frame durations measured');
  }
  final ms = [for (final d in durations) d.inMicroseconds / 1000.0]..sort();
  double percentile(double q) {
    final idx = (q * (ms.length - 1)).round().clamp(0, ms.length - 1);
    return ms[idx];
  }

  return BeautyFpsStats(
    frames: ms.length,
    medianMs: percentile(0.5),
    p95Ms: percentile(0.95),
    meanMs: ms.reduce((a, b) => a + b) / ms.length,
    p99Ms: percentile(0.99),
    minMs: ms.first,
    maxMs: ms.last,
    overBudget30: ms.where((v) => v > 1000 / 30).length,
  );
}
