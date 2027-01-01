# Slice E — iOS complex-timeline hang, text without drawtext, macOS 9.5

Base: main `b3fb9271`. Status: staged code + host tests;
simulator CI proof is wired (below) but has NOT RUN yet on this
exact head; real iPhone/iPad/Mac runs remain NOT RUN
(docs/DEVICE_MATRIX.md). No percentage/recount change: rows
9.5/9.7 stay PARTIAL.

## The problems (evidence at base)

1. **iOS text burn-in refused.** The bundled iOS FFmpeg is built
   with no external deps (`build-ios.sh`, TC_DEPS empty), so it
   has no `drawtext`/`subtitles`/`ass` filter. A drawtext graph
   hung the in-process front-end in the PR #152 simulator binary
   e2e, so text/caption/word-sticker export was refused on iOS
   and the binary e2e skipped text there.
2. **Complex-timeline in-process hang shape.** Overlay/sticker
   secondaries carried timestamps starting at their clip start,
   so FFmpeg framesync queues main-stream frames until the first
   secondary frame — unbounded on a long timeline with a late
   layer. The canvas-image background input looped unbounded
   (never EOF). Every input decoder + filtergraph spawned
   core-count threads. Captured stdout grew unbounded. No
   watchdog bounded any iOS run, and a repeat cancel could send
   a second SIGINT — FFmpeg's handler then calls `exit()`, which
   in-process kills the app. `tpad` was emitted by the blend
   path but missing from the FFmpeg filter allowlist.
3. **9.5 macOS universal.** `mediapipe_vision` ships no
   macos/x64 library and its native-assets hook throws for the
   Intel slice, so a universal app cannot include beauty. The
   app is arm64-only since slice 18, but packaging/artifact
   naming did not say so everywhere, and the beauty eligibility
   gate never received the Apple-Silicon flag.

## What changed

### Text burn-in without drawtext (pre-rendered overlay)

Chosen over building libass/freetype/fribidi/harfbuzz for iOS:
no new native deps, no fontconfig problem, correct Indic
shaping from Flutter's text engine (drawtext does not shape),
and it reuses the proven shape-sticker raster+overlay pattern.

- `MediaGateway.supportsDrawtext` (false only on iOS).
- Planner `TextBurnInMode.prerenderedOverlay`: one transparent
  PNG input per text segment (line × time window; typewriter
  prefixes and lyrics lines are segments, capped at 1024
  fail-closed), looped bounded from t=0, composited with
  `overlay` + `enable` window. Decoration (stroke/shadow/glow/
  background) is baked into the PNG; animation alpha/scale/
  offset and motion-attach expressions are the identical
  formulas the drawtext path used, translated to overlay
  geometry. Graph contains no `drawtext`.
- `text_overlay_raster.dart` paints segments with the bundled
  OFL families/weights and preview decoration shadows;
  unknown font / encode failure refuses the export by name.
- Controller wires mode + per-job segment dir + rasterise
  after planning (export and cover); the iOS enqueue refusal
  is retired.

### Hang hardening

- Planner: overlay-clip and raster-sticker secondaries are
  `tpad`-ed with transparent frames from t=0 to the timeline
  end (`setpts=PTS-start/TB` first — tpad re-bases at the first
  frame's PTS, so without the shift content lands a full
  start-duration late; the blend path had that bug and is fixed
  too, with a blue-overlay pixel assertion in the host test); canvas background loop is `-t`-bounded. `tpad` added to
  the FFmpeg filter allowlist + component assertion
  (common.sh) — this also fixes blend exports on bundled
  builds.
- iOS gateway: decoder/filter/filtergraph threads capped at 2
  (`iosBoundedThreadArgs`); export stall watchdog (90s no
  progress) + generous overall cap, cancel exactly once, named
  failure; a native run that ignores cancel wedges the gateway
  and later calls fail fast with a restart message instead of
  queueing forever. Non-export runs are timeout-bounded with
  the same cancel-once path.
- Swift runner: SIGINT at most once per run; stdout/stderr
  capture bounded to a 4 MiB tail (progress parsed streaming).

### macOS 9.5 — arm64-only honest gate (chosen over Intel fallback)

Intel fallback would require forking/vendoring the
mediapipe_vision hook or a conditional dependency so the x64
slice builds without beauty — not done here; the gate is made
honest and fail-closed instead:

- Beauty eligibility now actually receives the Apple-Silicon
  flag (`Abi.current()`); on Intel, beauty is labelled
  unavailable ("no macos/x64 MediaPipe library… Editing and
  export still work") instead of failing inside the runtime.
  This also covers any future universal build's Intel slice.
- Release artifact renamed `tongcut-macos-arm64-UNSIGNED…`;
  `package-dmg.sh` refuses non-arm64-only apps and names the
  DMG `TongCut-<version>-arm64.dmg`;
  `verify-macos-arm64.sh` states Intel unsupported.
- Row 9.5 stays PARTIAL: Intel Macs cannot run TongCut.

## Simulator CI proof design (wired, NOT RUN on this head)

- `ios-ffmpeg.yml`: asserts `CONFIG_TPAD_FILTER=yes` and
  drawtext absent in both iOS slices; RunnerTests gain
  `testNoDrawtextFilterInBundledBuild`,
  `testComplexTimelineGraphCompletes` (late tpad overlay +
  looped PNG text overlay + audio mix, thread-capped, progress
  + reuse) and `testDoubleCancelDoesNotKillApp`.
- Binary e2e (flutter-ci iOS simulator step): complex timeline
  on every platform now — text + late caption + word sticker +
  shape sticker, export, probe assert, text-window frame
  extract. No iOS text skip.
- Host: `test/slice_e_ios_text_hang_test.dart` (planner mode,
  Gurmukhi raster pixels, real-FFmpeg complex export with
  burned-text pixel check, watchdog/wedge, thread caps, beauty
  gate).

## NOT RUN / not claimed

- Real iPhone/iPad (install, VideoToolbox on silicon, thermal,
  Photos UI by hand), real Intel/Apple-Silicon Mac, signed/
  notarized/store builds.
- Simulator XCTest + binary e2e on this exact head (CI must run
  green before claiming them).
- Text rotation layer animation on iOS (still refused, same as
  drawtext layers); word-level karaoke (unchanged).
