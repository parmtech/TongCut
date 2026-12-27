# Colour wheels + adjustment layers

Status: wired in the app (this slice). Device GPU parity and
real-device runs NOT RUN — evidence below is local/CI only.

## Colour wheels (lift / gamma / gain)

- Model: `tongcut_colour` `ColourWheels` (lift = shadows,
  gamma = midtones, gain = highlights; each a position in the
  unit disc — red 0°, green 120°, blue 240° — plus a luminance
  slider −1..1, and a preserve-lightness flag), now carried by
  the shared render-graph grade node (`ColourGradeNode.wheels`)
  alongside adjustment / HSL / curves / LUT. Identity wheels
  are omitted from JSON, so pre-wheels project files and graph
  hashes for un-wheeled grades are unchanged.
- UI: Filters sheet **Wheels** tab — three draggable hue discs
  (own painter, no external assets), per-band luminance
  sliders, preserve-lightness switch, reset. Drafts on drag,
  one undoable command on release, double-tap recentres.
- Export: one FFmpeg `colorbalance`
  (`rs/gs/bs` = lift, `rm/gm/bm` = gamma, `rh/gh/bh` = gain,
  `pl` = preserve lightness), compiled after curves and before
  the LUT, in the same graph preview uses. Overlay clips carry
  wheels too (same grade chain).
- Preview: wheels are an advanced grade part — the fixed GPU
  shader cannot carry them, so the CPU still reference applies
  them (`applyColourWheelsRgb`). Band weights were measured
  against real FFmpeg `colorbalance` on a grey ramp (shadows
  act below lightness ≈0.25, midtones peak ≈0.25 and fade by
  ≈0.44, highlights rise to a plateau by ≈0.44; throw ≈0.7×
  the offset). Documented approximation, close not
  pixel-identical; device parity NOT RUN.

## Adjustment layers

- Model: a timed clip on an effect track named **Adjustment**
  carrying clip property `adjustmentLayer` =
  `{enabled, opacity, grade}`, where `grade` is the identical
  `ColourGradeNode` JSON a video clip carries (adjustment /
  HSL / curves / wheels / LUT). The clip's start/duration is
  the layer range, so trimming/moving the clip retimes the
  layer. Round-trips the `.tongcut` format.
- UI: Filters sheet **Layers** tab — add at playhead (inherits
  the selected clip's grade when non-identity, else an own
  starter grade: teal-leaning lift, warm gain, saturation
  +15), layer list with range/opacity, opacity slider,
  enabled switch, reset grade, delete. When a layer clip is
  selected, every grade tab (Adjust / HSL / Curves / Wheels /
  LUT, pack filters) edits that layer's grade; render presets
  stay video-clip only and the sheet says so. All writes are
  single undoable commands.
- Export: the layer composites in **track order** over
  everything below it (base, overlays, text, stickers,
  range effects below it; tracks added above it later are not
  graded by it). Implementation is a split/blend fragment:
  grade one copy of the composited frame (linear grade chain
  + LUT at its own intensity), then
  `blend=all_mode=normal:all_opacity=<1−opacity>` with the
  original on the blend's top input and
  `enable='between(t,start,end)'` (export-time, transition
  shifts applied). FFmpeg `blend` passes its top input through
  when `enable` is off, so outside the range the frame is
  exactly the ungraded composite, opacity is a true mix (not
  slider scaling), and even a LUT is time-gated. Disabled /
  zero-opacity layers composite nothing; an identity grade
  warns; unreadable layer data or a missing LUT file refuses
  the export (fail closed, same rule as clip grades).
- Preview: `previewLayersAt` lists the layer in paint order;
  the CPU still reference applies the layer grade as a
  post-transform stage mixed by opacity (same grade, same
  opacity maths as the blend). Grain in a layer, an unreadable
  layer, or a layer LUT different from the clip grade's LUT
  route to the labelled FFmpeg graph still, which compiles
  the identical split/blend fragment. Honest limit, labelled
  in the sheet: the still preview grades the base composite —
  overlay/text layers above the base are not layer-graded in
  preview (export grades every track below the layer), the
  same limit range effects carry. Adjustment stages apply
  after a range preset in preview; export applies strict
  track order.

## Evidence (this slice, local)

- `packages/tongcut_render`: 114/114 tests, 440 assertions
  (wheels JSON/identity/filter order, CPU band selectivity,
  CPU routing, adjustment opacity mix, grain/unreadable/LUT
  routing).
- `apps/tongcut` `test/colour_wheels_adjustment_test.dart`:
  11/11, including real-FFmpeg pixel proof on synthetic clips
  (distro FFmpeg, libx264): lift-red wheels push a dark
  frame's red channel up; an exposure layer at opacity 0.5
  leaves frames before/after its 1–3 s range at the source
  value and mixes halfway inside; an overlay below the layer
  is graded inside the range. Existing
  `test/colour_grade_test.dart` still passes.
- Design screenshots from actual code (headless widget
  renders, not device screenshots):
  `tongcut-colour-wheels-phone-from-code.png`,
  `tongcut-colour-layers-phone-from-code.png` via the opt-in
  `TONGCUT_SCREENSHOT_DIR` harness.

## NOT RUN

- Real-device run (any platform), on-device GPU shader parity
  for wheels/layers, screen-reader traversal of the new tabs.
- Masked adjustment layers (grade inside a mask): the
  `tongcut_colour` package model supports a mask, the app
  layer does not expose one yet.
- Multiple simultaneous adjustment layers stack only when
  they sit on separate tracks; the Layers tab reuses one
  Adjustment track (clips on a track cannot overlap), so
  layers added from the tab are sequential.
