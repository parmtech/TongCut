# Keyframe depth (slice 5)

Effect-parameter keyframes, full-range speed with
variable-speed audio, chunked reverse, markers following
ripple. All undoable, preview = export from the one render
graph / filtergraph fragments. AI skipped. Device, signing,
store and screen-reader traversal NOT RUN.

## Effect-parameter keyframes

New core `KeyframeProperty` values, edited in Edit >
Keyframes beside position/scale/rotation/opacity/volume:

| Property | Range | Static home (base value) |
|---|---|---|
| Blur | 0–50 px | `blurSigma` clip property |
| Denoise | 0–30 | `denoise` clip property |
| Brightness / Contrast / Saturation | −100…100 | colour-grade adjustment sliders |
| Effect opacity | 0–1 | base value (default 1) |

A present track overrides the static value at every time
(same rule as transform tracks). Setting a base value in the
sheet writes through to the static home, so Filters/Effects
panels and the keyframe sheet never hold two static values.

Render: one `EffectKeyframesNode` carries the whole effect
stack (tracked parameters animated, the rest static); the
grade node drops its basic brightness/contrast/saturation
and no static blur/denoise nodes are added, so effect
opacity fades the stack as one.

- Brightness/contrast compile to a per-frame `geq`
  expression and saturation to a per-frame `hue` expression,
  using the same maths as the static grade — exact per frame.
- Blur/denoise have no per-frame FFmpeg parameter. The
  effected branch renders at the track maximum
  (`gblur`/`nlmeans`) and is alpha-blended over the original
  by `value(t)/max × effectOpacity(t)`. Endpoints are exact;
  intermediate frames are a labelled blend approximation,
  not a true intermediate sigma/strength. Alpha is preserved
  (geq alpha + overlay), so overlay transparency survives.
- The GPU shader cannot carry this node: preview routes to
  the labelled FFmpeg graph still compiling the identical
  fragment. It never shows the unfiltered clip as the result.
- Overlay clips compile the same fragment with the export
  start as time offset.
- On effect-range / adjustment clips only effect opacity
  applies (it fades the range effect/layer strength);
  other effect keyframes there warn in export instead of
  silently dropping. On text/caption/audio clips they warn
  as not applied.

## Speed 0.1x–100x + variable-speed audio

- Constant and custom-curve point sliders are log-scale
  (−1…2 → 10^v), so 0.1/1/10/100x are evenly spaced and the
  full blueprint range is UI-reachable. Verified by
  real-FFmpeg export: 0.1x (1s source → 10s timeline, pitch
  preserved) and 100x (4s source → ~0.04s).
- Variable-curve audio is segmented `atempo`, not
  average-speed: the clip-local timeline is partitioned at
  curve control points, subdivided to ≤0.5s slices (cap 64),
  each slice trimmed from the source-offset stream and
  `atempo`'d at its exact average speed (pitch preserved),
  then pad/trimmed to the slice's exact timeline duration
  (`atempo` output length is inexact on short slices and
  would drift) and concatenated. Sync is exact at every
  slice boundary. The same builder serves export base,
  overlay/audio clips, preview audio and audio extraction.

## Chunked reverse (+ variable curve)

- Reverse compiles as bounded chunks: split into ≤2s
  chunks (cap 64 chunks; longer clips use proportionally
  longer chunks so the graph stays bounded), reverse each,
  concatenate in reverse chunk order. Audio mirrors with
  `areverse`. No whole-clip buffer. Chunked output was
  verified frame-identical to whole-window reverse on
  synthetic media, and pixel/audio-order proof runs in
  `keyframe_depth_test.dart`.
- Variable curve + reverse is allowed everywhere (the old
  refusal is gone): chunk-reverse first, then the curve
  retimes in playback order — curve points run left-to-right
  as the reversed clip plays. Preview stills and preview
  audio use the same mapping.

## Markers follow ripple

- Ripple delete: markers inside the deleted clip are
  deleted with it; markers at/after its end shift by
  −duration.
- Ripple trim start/end: later markers shift by the trim
  delta; markers in the trimmed-away head/tail are deleted.
- Ripple duplicate: markers at/after the original end shift
  by +duration; the copy gets no markers.
- Speed ripple: markers inside the retimed clip scale
  proportionally with its duration; later markers shift by
  the delta.
- Beat markers follow the same rules. Non-ripple edits do
  not move markers. Every op is one undoable command, so
  deleted markers restore on undo.

## Proof

- `packages/tongcut_core` suites: effect property
  validation/evaluation/JSON, marker ripple rules.
- `packages/tongcut_render` suites: chunked reverse graph,
  chunk bounds, effect node compile/JSON/shader routing.
- `apps/tongcut/test/keyframe_depth_test.dart`: controller
  wiring + undo, log-slider/atempo/slice maths, real-FFmpeg
  brightness/saturation/effect-opacity/blur-edge pixels,
  0.1x/100x durations, variable-audio sync by tone
  frequency, chunked reverse and variable-curve+reverse
  pixel/audio order.
- Screenshots from code (headless, synthetic clips):
  `tongcut-effect-keyframes-phone-from-code.png`,
  refreshed `tongcut-motion-{keyframes,speed}-phone-from-code.png`.
