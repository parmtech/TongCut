# tongcut_core

Pure-Dart core of TongCut (blueprint slice S2). Zero platform
dependencies, zero pub dependencies.

## What's here

- **Model** — `Project`, `Timeline`, `Track` (video / overlay / text /
  sticker / audio / caption / effect), `Clip`, `Transition` (model
  placeholder), `CanvasSettings` (9:16, 16:9, 1:1, 4:5, original,
  custom), `MediaAsset`, `TimelineMarker`.
- **Edits** — split, trim start/end, move (incl. cross-track same
  type), reorder (re-packing), duplicate, delete / ripple delete,
  speed 0.1x–100x, replace media, freeze frame / reverse flags,
  magnet snapping. All immutable; illegal edits throw with a reason,
  nothing is silently clamped.
- **Keyframes** — position X/Y, scale, rotation, opacity, volume;
  linear / ease-in / ease-out / ease-in-out / hold interpolation.
  Split/trim/speed re-window keyframe tracks so animation stays
  continuous across edits.
- **Undo/redo** — command pattern (`EditorSession` + concrete
  commands), snapshot-based so every edit is reversible, with
  merge-key coalescing (drag gestures = one undo step), transactions,
  and a history cap.
- **`.tongcut` format** — versioned JSON envelope, schema v1,
  step-by-step migration hook (built-in v0 → v1), strict decoding:
  corrupt or newer-schema files fail loudly, never half-load.
- **Autosave** — snapshot model with FNV-1a corruption checksum +
  debounce policy; storage itself is the platform layer's job.
- **AI hooks** — `AiProvider` interface + `DisabledAiProvider` only.
  AI features are Phase 5; nothing here calls a network or a model.

## Not here (later slices)

Rendering/shaders/FFmpeg (S3/S7), media probing/proxies (S5),
timeline UI (S6), speed *curves* and transition rendering (S11),
colour/masks/beauty parameter models (S12/S13/S15 — they land in
`Clip.properties` / dedicated models then).

## Tests

No pub dependencies, so tests run offline with a plain runner
(exact pass/fail tally, non-zero exit on failure):

```sh
dart analyze
dart test/run_tests.dart
```

When `package:test` is available in CI the suites can be ported
mechanically; the harness API mirrors `test`/`expect` naming.
