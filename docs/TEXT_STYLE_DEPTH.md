# Text/caption style depth (slice 6)

Blueprint tally rows 5.9 (text stroke/shadow/glow/background
individually) and 5.16 (per-cue caption styling). Base: main
`5ff1a083`. AI skipped; captions stay manual. Own code, own OFL
font pack; no new assets.

## Per-property decoration

One model — `TextDecoration`
(`apps/tongcut/lib/editor/text_decoration.dart`) — stored on the
clip and read by both renderers, so preview = export parameters:

| Property | Controls | Preview | Export (FFmpeg drawtext) |
|---|---|---|---|
| Stroke | enable, colour, opacity, width | offset shadows in stroke colour (8 directions) | `borderw` / `bordercolor` |
| Shadow | enable, colour, opacity, X/Y offset | `Shadow` at offset | `shadowx` / `shadowy` / `shadowcolor` |
| Glow | enable, colour, opacity, radius | blurred shadows (blur = radius) | layered wide-border drawtext passes behind the glyphs (drawtext has no glow/blur option), widest/faintest first |
| Background | enable, colour, opacity, padding | box `Container` with stored padding | `box` / `boxcolor` / `boxborderw`, drawn as its own first pass (transparent glyphs) so glow sits over the box and under the text |

- Sizes are fractions of canvas height (like `fontSizeFraction`),
  so preview and every export tier scale together. Opacity lives
  in each colour's alpha channel.
- Stored keys: `textStroke*`, `textShadow*`, `textGlow*`,
  `textBackground*`. Legacy keys are mirrored back
  (`captionStroke*`, `captionShadow*`, `textBox`,
  `textBoxColorArgb`) and read as the same decoration, so caption
  presets and older drafts render exactly as before. Unset
  background padding keeps the legacy fixed 8px export box border
  / 8x4 preview padding.
- Glow/stroke/shadow follow text animation and lyrics segments:
  every drawtext pass shares position, timing, animation
  expressions and alpha, so glow fades/typewrites with the text.
  Glow border width is fixed at the base font size during scale
  animation (preview transform scales the blur with the text) —
  labelled approximation, same class as the stroke preview.
- Unreadable stored decoration (wrong types, out-of-range sizes)
  refuses export with the clip named; preview falls back to no
  decoration instead of crashing.
- Text sheet: "Stroke, shadow, glow, background" section replaces
  the old background-box switch; every change is part of the one
  undoable add/save command. Applying a pack text style sets the
  background flag from the style and keeps other decoration.

## Per-cue caption styling

- Captions sheet "This cue only" section (selected cue): size,
  colour, bold, font, alignment, position, and the full
  stroke/shadow/glow/background controls for that one cue.
  "Apply style to this cue only" (or Save) writes one undoable
  command and marks the cue `captionCueStyleCustomized`; the
  stale preset style JSON is removed from that cue.
- Applying a track style preset restyles only uncustomized cues
  and reports how many customized cues kept their style. New /
  imported captions still take the track preset.
- "Reset cue to track style" returns one cue to the current
  track preset (undoable). A caption added after changing the
  cue controls is born customized with that style.
- Preview overlay and export drawtext already read the flat clip
  properties, so a customized cue renders its own style in both;
  preview layer detail names `cue-style` and the decoration.

## Verification

- `apps/tongcut/test/text_style_depth_test.dart`: 12/12 — model
  round-trip + legacy fallback + unreadable-data refusal,
  controller undo/redo, per-cue apply/track-preset preservation/
  reset, export graph (stroke/shadow/box values, 3 glow passes),
  preview overlay shadows/box, Text + Captions sheet widget
  flows, and real-FFmpeg pixel proof (red stroke, blue shadow,
  green glow halo; customized cue's Matte Lemon box at the top
  while the track-style cue has none). Local distro FFmpeg;
  pinned LGPL build in CI.
- Screenshots from code (headless, synthetic fixture):
  `tongcut-text-decoration-phone-from-code.png`,
  `tongcut-caption-cue-style-phone-from-code.png` via
  `design_screenshots_test.dart`.
- Device / screen-reader traversal: NOT RUN.
