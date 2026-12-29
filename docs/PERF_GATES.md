# Performance gates (host regression harness)

Slice 14, blueprint 7.8. Code:
`apps/tongcut/lib/perf/perf_gate.dart` (median / baseline
comparison), `apps/tongcut/test/perf_gate_test.dart`
(workloads, env-gated), `tools/perf/baseline.json` (committed
baseline), `.github/workflows/perf-gates.yml` (CI job +
results artifact).

## What is measured (deterministic synthetic inputs)

Warmup + median of N per workload, JSON results artifact:

| Workload | Unit |
|---|---|
| `first_frame_pump` | Pump TongCutApp shell (empty home) to first frame, host widget test |
| `timeline_split_500clips` | 100 splits on a 500-clip timeline |
| `timeline_trim_500clips` | 100 tail trims on a 500-clip timeline |
| `timeline_undo_500clips` | 50 split commands + 50 undos, 500 clips |
| `project_serialize_500clips` | 5× `.tongcut` encode+decode, 500 clips |
| `preview_resolve` | 20× GPU program resolve + preview descriptor |
| `grade_bake` | 1× 33³ grade LUT bake (advanced grade point ops) |
| `export_planner_500clips` | 1× `planExport` graph build, 500 clips |
| `sticker_raster_480` | 5× animated-sticker frame raster at 480px |
| `catalog_lookup` | 2000× PA catalog lookups (call + strict) |

Baseline (measured 2026-12-29, dev host linux x64 shared,
`flutter test` JIT; host-labelled in the JSON): first-frame
20.4 ms, split 20.9 ms, trim 14.4 ms, undo 10.0 ms, serialize
84.0 ms, preview resolve 6.0 ms, grade bake 11.2 ms, export
planner 112.6 ms, sticker raster 70.9 ms, catalog 0.64 ms.
A same-day rerun gated 0.93×–1.16× of baseline.

## Gate rule (anti-flake by design)

Fail only on a **large** regression: median **> 2× baseline
AND > 5 ms over baseline**. The 5 ms floor keeps
sub-millisecond workloads (catalog lookup) from flaking on
shared runners. A measured workload with no baseline entry, or
a baseline workload that stops being measured, also fails —
coverage must not silently drop, and new workloads are
baselined deliberately.

Refresh the baseline by hand from a `perf-results.json`
artifact (update the host label + date); never auto-commit CI
numbers, and never refresh to hide a real regression without
naming it in the PR.

Run locally:

```sh
cd apps/tongcut
TONGCUT_PERF_GATE=1 flutter test --concurrency=1 test/perf_gate_test.dart
# smoke (60 clips, numbers only, no gate):
TONGCUT_PERF_GATE=1 TONGCUT_PERF_SMALL=1 flutter test --concurrency=1 test/perf_gate_test.dart
```

The harness is env-gated so the sharded `flutter-ci` suite
never pays for it; `perf-gates.yml` runs it on PRs touching
app/packages/perf paths with a 20-minute timeout and uploads
`perf-results.json` either way.

## Honest limits — NOT device numbers

- Host-only synthetic workloads under the test JIT. **Not**
  device preview fps, **not** 1080p/4K export time on
  hardware, **not** peak memory, **not** low-end proxy
  smoothness. Those remain device-matrix items: NOT RUN.
- `first_frame_pump` is a widget-test shell pump (empty home),
  not a shipped-binary cold start. The Linux bundle headless
  launch smoke in `flutter-ci` proves the built binary starts
  and draws; timing it on shared runners would be noise, so it
  is not gated.
- CI runners differ from the baseline host; the 2× + 5 ms rule
  is the tolerance for that, at the cost of only catching
  large regressions. That trade is deliberate and stated.
