# Layer animation + effect libraries

Slice 2 of the 2026-12-28 blueprint tally (rows 3.7 video
effects, 3.8 body effects, 3.9 photo effects, 3.10 animation
in/out/combo har layer layi). Own presets only; AI skipped;
device proof NOT RUN (baad vich, owner direction).

## Layer animation in / out / combo

Every clip can carry one animation set (Effects sheet >
Animation, undoable, JSON-safe `layerAnimation` clip property
round-tripping the `.tongcut` draft):

- **In** (11 presets + none): fade, slide from left/right/up/
  down, zoom in, pop, spin in, drop bounce, swing, soft zoom.
- **Out** (11 + none): fade, slide to left/right/up/down,
  zoom out, shrink, pop out, spin out, drop away, swing.
- **Combo** loop (9 + none): pulse, float, sway, spin, shake,
  bounce, drift, flicker, heartbeat.
- In/out durations 0.1–3.0s each; when in+out would overlap
  the clip both scale down proportionally to meet exactly.
  Combo amplitude fades with the in/out envelope so it never
  fights the entrance/exit.

One analytic formula set (`editor/layer_animation.dart`)
drives every layer type:

| Layer | Preview | Export |
|---|---|---|
| Base video/photo, overlay, sticker-media | sampled into the shared motion node (shader/CPU preview) | same sampled tracks as FFmpeg expressions |
| Text / caption / word sticker | overlay transform at playhead | drawtext alpha/x/y/fontsize expressions, composing with text animation |
| Shape sticker | overlay transform | scale/rotate/alpha + overlay x/y expressions on a fixed canvas |
| Audio | preview-mix gain envelope | volume expression in the mix chain |
| Effect range / adjustment | graph still with evaluated strength | maskedmerge strength envelope over the range |

Honest limits, labelled in the sheet and refused at export
rather than substituted: rotation presets cannot burn into
drawtext (disabled for text layers); visual-only presets are
disabled for audio (only the fade/volume component applies);
PiP/blend cannot combine with animated scale/position/
rotation (existing static-box rule). Sampled motion tracks
are capped and collinear-pruned — FFmpeg's expression parser
rejects deeply nested `if()` chains (~90 levels measured).

## Video / body / photo effect libraries

Own catalogue (`editor/effect_library.dart`), stackable per
clip with per-effect strength, or added as a timed
effect-range clip (whole frame):

- **Video (14):** RGB split, glitch grain, pixelate, sketch,
  neon edges, posterize, invert, thermal, light trail, echo
  mix, drift scroll, pulse vignette, sharpen pop, dream glow.
- **Body (8):** outline glow, neon outline, aura halo,
  silhouette, shadow trail, echo ghost, edge pop, spotlight.
  Classic-CV edge/glow/trail looks — **no segmentation model**
  (AI skipped), so they follow subject edges and motion, not
  a body mask. Labelled in the sheet.
- **Photo (8):** faded film, sepia print, lemon duotone,
  instant frame, halftone dots, cross process, soft glow,
  B&W contrast. Apply to photo clips in the timeline (base/
  overlay stills) and as ranges.

Preview = export: base-clip stacks and range stacks route
preview to the labelled FFmpeg graph still compiling the
identical fragment; overlay stacks are outlined/labelled
export-applied like blend/PiP. Temporal effects (trail/echo/
scroll/glitch) show their first-frame state in a still,
labelled. Library effects cannot apply to text, shape-sticker,
audio or adjustment layers (disabled in the sheet, refused at
export if stored). All presets compile to LGPL core FFmpeg
filters only (never GPL eq/boxblur/hqdn3d); the filters used
were added to the pinned-build allowlist
(`native/ffmpeg/scripts/common.sh`), together with geq/
maskedmerge/deshake/acrossfade which the planner already
emitted.

## Verification

`apps/tongcut/test/layer_animation_effects_test.dart`:
model/evaluation for every preset, catalogue + every preset
run in real FFmpeg, controller undo/redo, preview layers +
audio gain, planner refusals, sheet + preview-stage widget
tests, and a real-FFmpeg export with pixel/audio proof (base
slide-in + sepia stack, overlay zoom + invert, text pop,
shape spin, range thermal envelope, audio fade envelope).
Design screenshots from code (headless, synthetic):
`tongcut-layer-animation-phone-from-code.png`,
`tongcut-effect-library-phone-from-code.png`.
Device/screen-reader NOT RUN.
