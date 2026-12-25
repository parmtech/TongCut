/// Perf sample/stats/budget arithmetic.
library;

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

void registerPerfSuite(Harness h) {
  h.test('sample fps and realtime factor', () {
    final sample = PerfSample(name: 'proxy', elapsedMs: 500, frames: 30);
    h.expectClose(sample.framesPerSecond, 60);
    h.expectClose(sample.realtimeFactor(1), 2);
    final zero = PerfSample(name: 'x', elapsedMs: 0, frames: 0);
    h.expectEq(zero.framesPerSecond, 0.0);
    h.expectThrows<ArgumentError>(
      () => PerfSample(name: 'x', elapsedMs: -1, frames: 0),
    );
  });

  h.test('stats median, p95, mean, min, max', () {
    final stats = PerfStats([10, 20, 30, 40, 100]);
    h.expectEq(stats.count, 5);
    h.expectEq(stats.min, 10.0);
    h.expectEq(stats.max, 100.0);
    h.expectClose(stats.mean, 40);
    h.expectEq(stats.median, 30.0);
    h.expectEq(stats.p95, 100.0);
    h.expectEq(PerfStats([1, 3]).median, 2.0);
    h.expectThrows<ArgumentError>(() => PerfStats([]));
  });

  h.test('4K to 960x540 proxy is within budget', () {
    const budget = ProxyPerfBudget();
    h.expectListEq(
      budget.check(
        sourceWidth: 3840,
        sourceHeight: 2160,
        proxyWidth: 960,
        proxyHeight: 540,
        proxyFps: 30,
      ),
      const <String>[],
    );
  });

  h.test('oversized proxy breaks budget with reasons', () {
    const budget = ProxyPerfBudget();
    final problems = budget.check(
      sourceWidth: 3840,
      sourceHeight: 2160,
      proxyWidth: 2560,
      proxyHeight: 1440,
      proxyFps: 120,
    );
    h.expectEq(problems.length, 3);
  });
}
