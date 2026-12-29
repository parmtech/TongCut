# Canvas depth

Burn-down slice 1 (2026-12-27): the canvas is no longer ratio
chips only. The Canvas tool opens a sheet with:

- **Ratio**: 9:16 / 16:9 / 1:1 / 4:5, **Original** (matches the
  first base clip's source dimensions) and **Custom** width/height.
  Changing ratio preserves every depth setting below.
- **Crop**: left/right/top/bottom insets (fractions of the source
  frame, applied in source space before flip/rotate).
- **Rotate**: quarter turns (90° left/right) plus fine rotation
  -45..45° (corners reveal the background).
- **Flip**: horizontal / vertical.
- **Zoom & pan**: foreground scale relative to fit-to-canvas
  (0.25..3 in the sheet, model allows 4) and centre offsets.
- **Background**: solid colour (swatches), **blur fill** (the same
  cropped/flipped/rotated frame cover-scaled + `gblur`, optional
  dim), or a user **image** (path or system picker, cover-scaled,
  optional dim). A missing image file refuses export with the path
  named — never a silent colour substitution.
- **Frame border**: none / solid / double, width as a fraction of
  the canvas short side, colour swatches. Drawn over the finished
  picture (overlays/text included).

## Model and undo

State lives on `CanvasSettings` (tongcut_core), JSON-round-tripped
with defaults: projects saved before this slice load as plain
(identity transform, colour background, no frame). Invalid
combinations (crop leaving <5% of the frame, image background
without a path, out-of-range values) throw at construction/load.
Every sheet control commits one undoable command; sliders commit
on release, not per tick.

## Preview = export

The canvas state rides the shared render graph
(`RenderCanvas` in tongcut_render, mapped by
`renderCanvasFor` in the export planner): one compiler emits the
canvas stage (crop → flip → transpose → fine rotate → fit/zoom/pan
overlay over the background) for both the preview descriptor and
the export filtergraph, and the frame drawbox at the end of the
base graph (the planner draws the identical drawbox again after
overlay/text compositing).

- Colour background + crop/flip/rotate/zoom/pan/frame: the GPU
  shader and CPU reference map the same geometry (flip + frame
  are shader uniforms; fine-rotation fit is folded into scale).
  Colour stages after the canvas stage grade the composited
  frame, background included — in export and preview alike.
- Blur/image backgrounds preview live in the shader (cover
  fill + Gaussian / cover image, dimmed; measured canvas-blur
  mean 1.867/255 vs export, docs/PREVIEW_PARITY.md). A missing
  background image, and canvas transform combined with a
  motion/transform node, show an FFmpeg still rendered from the
  identical export graph, labelled as such. The untransformed
  clip is never shown as the result; decoder-texture preview
  is likewise disabled for any non-plain canvas.
- Overlay/text/sticker layers keep canvas coordinates (the canvas
  transform applies to base clips); mask/chroma reveal uses the
  background colour, warned when the background is blur/image.
- Gaps between base clips show the background colour, or the
  background image; blur gaps use the colour (no clip to blur).

## Evidence

Host/CI only; device behaviour NOT RUN. Local tallies at the
slice head are recorded in the PR and docs/STATUS.md: core and
render package suites, app canvas tests incl. real-FFmpeg
synthetic quadrant-clip pixel checks (crop+flip, quarter-turn,
colour background + frame, blur fill, image fill, fine
rotation/zoom/pan), and headless design screenshots from the
actual code (phone + desktop, canvas sheet).
