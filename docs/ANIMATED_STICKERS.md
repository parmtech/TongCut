# Animated stickers (slice 12, blueprint 5.13)

Own animated stickers, preview = export. No third-party or
other-editor artwork, code or assets; AI untouched; beauty
landmark model not involved.

## Format: `tongcut-animated-sticker` v1

One declarative JSON document per sticker
(`assets/starter/stickers/anim-<id>.json`, generated in-house by
`assets/starter/generate_assets.py`):

- Fixed square viewBox (240), `durationMs` loop length, default
  `loopMode` (`loop` / `pingPong` / `once`).
- `elements[]`: own vector shapes (`circle`, `ellipse`, `rect`,
  `polygon`, `polyline`) and text glyphs (bundled OFL font ids
  only), each with fill/stroke and a pivot.
- Per-element `keyframes[]`: normalised time `t` (0..1, strictly
  increasing) with `dx`/`dy` (viewBox units), `scale`,
  `rotationDeg`, `opacity`, and `easing` to the next keyframe
  (`linear` / `easeIn` / `easeOut` / `easeInOut` / `step`).

There is no code, script, expression language or external
reference in the format. The parser
(`apps/tongcut/lib/editor/animated_sticker.dart`) fails closed
with `FormatException` on anything outside the allowlist —
unknown keys/shapes/easings/fonts, external refs, out-of-range
numbers, unsorted keyframes, zero-size geometry — like the SVG
sticker parser, rather than drawing a partial sticker.

## Starter set (pack 1.3.0, 186 assets)

14 own animated stickers, licence-recorded per asset in the pack
manifest (MIT, created in-house, redistribution + use in user
exports allowed), bundled byte-identical into the app and
drift-tested (`test/asset_pack_test.dart`, generator `--check`):
bounce-arrow, pulse-heart, pulse-star, spin-badge, typing-dots,
sparkle-burst, ring-bell, follow-button, countdown-ring,
wave-hand, check-pop, music-notes, confetti-fall, orbit-dots.

## Wired

- **One frame-at-time math**: `evaluateAnimatedSticker` maps
  clip-local time through the loop mode to per-element transforms.
  The Stickers-sheet live previews (ticker-driven), the editor
  preview overlay (painted at the playhead instant, so scrubbing
  and playing show the frame export encodes there, composed with
  layer animation + motion attach like shape stickers) and the
  export rasteriser all paint through it.
- **Sheet**: "Own animated stickers" section with live animated
  previews, loop-mode selector (Loop / Ping-pong / Once) and the
  shared size/duration controls; tap adds an undoable sticker clip
  at the playhead. Loop mode of animated clips already on the
  timeline is changeable in the sheet (undoable).
- **Project format**: clip properties `stickerAnimId` +
  `stickerAnimLoop` (+ `stickerSizeFraction`/`textX`/`textY`, same
  geometry conventions as shape stickers). Additive: old projects
  load unchanged.
- **Export**: the controller rasterises one transparent PNG per
  export frame (frame i sampled at i/fps clip-local seconds, cap
  7200 frames) from the same evaluation; the planner composites
  the image2 sequence with FFmpeg `overlay` at the preview
  geometry/timing, including layer-animation/motion-attach
  transforms (shared raster-sticker path with SVG shapes). Cover
  export takes the same sequence. A missing/corrupt sticker asset
  or missing frame sequence **refuses** the export — never a
  silent static frame or dropped layer. Preview layer list names
  the layer `animated:<id>`.

## Verification (host, this slice)

- `test/animated_sticker_test.dart` 9/9: starter set parses +
  licence records + raster pixels; parser fail-closed table (17
  cases); easing/loop-mode/determinism math; export sequence
  frames byte-identical to single-frame preview raster at i/fps +
  centroid movement; planner overlay args + missing-sequence
  refusal; controller add/loop undo-redo + project round-trip +
  old project loads; sheet live preview advances + tap adds clip
  with chosen loop mode; playhead widget + labelled error; real
  FFmpeg export pixel proof (Matte Lemon centroid moves down
  between raised/landed instants; distro FFmpeg locally, pinned
  LGPL in CI).
- Generator `--check` PASS 186; pack drift/manifest suites
  updated to 1.3.0 / 186 / 74 stickers.

Note for widget tests: the sheet's live previews keep scheduling
frames, so `pumpAndSettle` never settles while the Stickers sheet
is open — pump fixed durations instead (existing sheet tests
adjusted).

## Not done / NOT RUN

- Real-device rendering/export of animated stickers — NOT RUN.
- Photo editor: animated stickers are not offered there (photo is
  a still; shape/word stickers unchanged).
- Downloadable/larger sticker packs and the 10,000+ template
  expansion stay later (owner backlog).
- Percentage not re-credited in this slice.
