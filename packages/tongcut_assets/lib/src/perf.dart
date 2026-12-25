/// Performance samples and budgets for proxy editing.
///
/// Numbers here are measured by the caller (tool/proxy_perf.dart on
/// synthetic 4K media, or the app on a device); this file only does
/// the arithmetic and budget checks honestly.
library;

/// One measured operation (proxy generation, preview frame, export).
class PerfSample {
  /// Creates a sample.
  PerfSample({
    required this.name,
    required this.elapsedMs,
    required this.frames,
    this.bytes = 0,
  }) {
    if (elapsedMs < 0 || !elapsedMs.isFinite) {
      throw ArgumentError.value(elapsedMs, 'elapsedMs', '>= 0');
    }
    if (frames < 0) throw ArgumentError.value(frames, 'frames', '>= 0');
    if (bytes < 0) throw ArgumentError.value(bytes, 'bytes', '>= 0');
  }

  /// Operation name, e.g. `proxy-generate`.
  final String name;

  /// Wall-clock milliseconds.
  final double elapsedMs;

  /// Frames processed.
  final int frames;

  /// Output bytes, when relevant.
  final int bytes;

  /// Processed frames per second (0 when nothing was measured).
  double get framesPerSecond =>
      elapsedMs <= 0 ? 0 : frames / (elapsedMs / 1000);

  /// Speed relative to realtime for [mediaSeconds] of media
  /// (2.0 = twice as fast as playback).
  double realtimeFactor(double mediaSeconds) =>
      elapsedMs <= 0 ? 0 : mediaSeconds / (elapsedMs / 1000);

  /// JSON form for perf reports.
  Map<String, Object?> toJson() => {
        'name': name,
        'elapsedMs': double.parse(elapsedMs.toStringAsFixed(1)),
        'frames': frames,
        'bytes': bytes,
        'framesPerSecond': double.parse(framesPerSecond.toStringAsFixed(2)),
      };
}

/// Summary statistics over repeated samples of one operation.
class PerfStats {
  /// Creates stats from raw millisecond values.
  PerfStats(List<double> valuesMs)
      : values = List.unmodifiable([...valuesMs]..sort()) {
    if (values.isEmpty) {
      throw ArgumentError('PerfStats needs at least one value');
    }
  }

  /// Sorted values, milliseconds.
  final List<double> values;

  /// Sample count.
  int get count => values.length;

  /// Minimum.
  double get min => values.first;

  /// Maximum.
  double get max => values.last;

  /// Mean.
  double get mean => values.fold(0.0, (a, b) => a + b) / count;

  /// Median.
  double get median {
    final mid = count ~/ 2;
    return count.isOdd ? values[mid] : (values[mid - 1] + values[mid]) / 2;
  }

  /// 95th percentile (nearest-rank).
  double get p95 {
    final rank = (0.95 * count).ceil();
    return values[(rank < 1 ? 1 : rank) - 1];
  }
}

/// Budget a proxy must meet to be worth previewing on low-end
/// hardware: far fewer pixels than the source, capped fps.
class ProxyPerfBudget {
  /// Creates a budget.
  const ProxyPerfBudget({
    this.maxPixelRatio = 0.15,
    this.maxLongSide = 1280,
    this.maxFps = 60,
  });

  /// Proxy pixels / source pixels ceiling (4K -> 960x540 is 0.0625).
  final double maxPixelRatio;

  /// Proxy long-side ceiling.
  final int maxLongSide;

  /// Proxy fps ceiling.
  final double maxFps;

  /// Problems for a proxy of [proxyWidth]x[proxyHeight] at
  /// [proxyFps] standing in for a [sourceWidth]x[sourceHeight]
  /// source; empty = within budget.
  List<String> check({
    required int sourceWidth,
    required int sourceHeight,
    required int proxyWidth,
    required int proxyHeight,
    required double proxyFps,
  }) {
    final problems = <String>[];
    final ratio = (proxyWidth * proxyHeight) / (sourceWidth * sourceHeight);
    if (ratio > maxPixelRatio) {
      problems.add(
        'proxy pixel ratio ${ratio.toStringAsFixed(3)} exceeds '
        'budget $maxPixelRatio',
      );
    }
    final longSide = proxyWidth > proxyHeight ? proxyWidth : proxyHeight;
    if (longSide > maxLongSide) {
      problems.add('proxy long side $longSide exceeds budget $maxLongSide');
    }
    if (proxyFps > maxFps) {
      problems.add('proxy fps $proxyFps exceeds budget $maxFps');
    }
    return problems;
  }
}
