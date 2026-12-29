import 'dart:convert';

/// Host performance regression gate (slice 14, blueprint 7.8).
///
/// What this is: deterministic synthetic workloads measured on
/// the CI/dev host (median of N after warmup), compared against
/// a committed baseline (`tools/perf/baseline.json`). The gate
/// fails only on a LARGE regression (>2x baseline median AND
/// >5 ms over baseline, so sub-millisecond noise never flakes
/// CI). What this is NOT: device fps, export time on hardware,
/// or a cold-start claim for a shipped binary — those stay in
/// the device matrix (NOT RUN). See docs/PERF_GATES.md.
const double kPerfRegressionFactor = 2.0;
const double kPerfRegressionFloorMs = 5.0;

/// One measured workload: median wall time of one iteration
/// (an iteration may batch many operations; [unit] says what).
class PerfMeasurement {
  const PerfMeasurement({
    required this.name,
    required this.medianMs,
    required this.minMs,
    required this.iterations,
    required this.unit,
  });

  final String name;
  final double medianMs;
  final double minMs;
  final int iterations;
  final String unit;

  Map<String, Object?> toJson() => {
    'name': name,
    'medianMs': _round(medianMs),
    'minMs': _round(minMs),
    'iterations': iterations,
    'unit': unit,
  };

  static double _round(double v) => double.parse(v.toStringAsFixed(3));
}

/// Median of [values] (sorted copy; input untouched).
double perfMedian(List<double> values) {
  if (values.isEmpty) throw ArgumentError('perfMedian: no values');
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// Times [body] with [warmup] unmeasured runs then [iterations]
/// measured runs; returns the median. [body] may be async.
Future<PerfMeasurement> measurePerf(
  String name,
  String unit,
  Future<void> Function() body, {
  int warmup = 2,
  int iterations = 7,
}) async {
  for (var i = 0; i < warmup; i++) {
    await body();
  }
  final samples = <double>[];
  for (var i = 0; i < iterations; i++) {
    final watch = Stopwatch()..start();
    await body();
    watch.stop();
    samples.add(watch.elapsedMicroseconds / 1000);
  }
  samples.sort();
  return PerfMeasurement(
    name: name,
    medianMs: perfMedian(samples),
    minMs: samples.first,
    iterations: iterations,
    unit: unit,
  );
}

/// Committed baseline: workload name -> baseline median ms.
/// Parsed from `tools/perf/baseline.json` (host-labelled).
Map<String, double> parsePerfBaseline(String jsonText) {
  final decoded = jsonDecode(jsonText);
  if (decoded is! Map) {
    throw const FormatException('perf baseline: top level not an object');
  }
  final workloads = decoded['workloads'];
  if (workloads is! Map) {
    throw const FormatException('perf baseline: missing "workloads"');
  }
  final result = <String, double>{};
  for (final entry in workloads.entries) {
    final value = entry.value;
    final median = value is Map ? value['medianMs'] : value;
    if (median is! num || median <= 0) {
      throw FormatException(
        'perf baseline: "${entry.key}" has no positive medianMs',
      );
    }
    result['${entry.key}'] = median.toDouble();
  }
  if (result.isEmpty) {
    throw const FormatException('perf baseline: no workloads');
  }
  return result;
}

/// One gate verdict line.
class PerfGateResult {
  const PerfGateResult({
    required this.name,
    required this.medianMs,
    required this.baselineMs,
    required this.regressed,
    required this.note,
  });

  final String name;
  final double medianMs;
  final double? baselineMs;
  final bool regressed;
  final String note;

  double? get ratio => baselineMs == null ? null : medianMs / baselineMs!;
}

/// Compares [measurements] against [baseline]. A workload
/// regresses only when median > factor x baseline AND median
/// exceeds baseline by more than the floor (noise guard).
/// A measured workload missing from the baseline is a failure
/// (new workload must be baselined deliberately, not silently
/// ungated); a baseline workload not measured is also a
/// failure (harness must not quietly drop coverage).
List<PerfGateResult> comparePerfBaseline(
  List<PerfMeasurement> measurements,
  Map<String, double> baseline, {
  double factor = kPerfRegressionFactor,
  double floorMs = kPerfRegressionFloorMs,
}) {
  final results = <PerfGateResult>[];
  final measured = <String>{};
  for (final m in measurements) {
    measured.add(m.name);
    final base = baseline[m.name];
    if (base == null) {
      results.add(
        PerfGateResult(
          name: m.name,
          medianMs: m.medianMs,
          baselineMs: null,
          regressed: true,
          note: 'no baseline entry — baseline it deliberately',
        ),
      );
      continue;
    }
    final regressed = m.medianMs > base * factor && m.medianMs - base > floorMs;
    results.add(
      PerfGateResult(
        name: m.name,
        medianMs: m.medianMs,
        baselineMs: base,
        regressed: regressed,
        note: regressed
            ? 'REGRESSION ${m.medianMs.toStringAsFixed(2)}ms vs '
                  'baseline ${base.toStringAsFixed(2)}ms '
                  '(${(m.medianMs / base).toStringAsFixed(2)}x)'
            : 'ok ${m.medianMs.toStringAsFixed(2)}ms vs baseline '
                  '${base.toStringAsFixed(2)}ms '
                  '(${(m.medianMs / base).toStringAsFixed(2)}x)',
      ),
    );
  }
  for (final name in baseline.keys) {
    if (!measured.contains(name)) {
      results.add(
        PerfGateResult(
          name: name,
          medianMs: 0,
          baselineMs: baseline[name],
          regressed: true,
          note: 'baseline workload was not measured',
        ),
      );
    }
  }
  return results;
}

/// JSON results document written as the CI artifact (and used
/// to refresh the baseline deliberately, by hand, with the
/// host label updated — never auto-committed).
String perfResultsJson({
  required List<PerfMeasurement> measurements,
  required String hostLabel,
  required DateTime measuredAt,
}) {
  return const JsonEncoder.withIndent('  ').convert({
    'format': 'tongcut-perf-results',
    'version': 1,
    'host': hostLabel,
    'measuredAt': measuredAt.toUtc().toIso8601String(),
    'note':
        'Host-only synthetic workloads. Not device fps, not '
        'hardware export time, not shipped-binary cold start.',
    'workloads': {
      for (final m in measurements) m.name: m.toJson()..remove('name'),
    },
  });
}
