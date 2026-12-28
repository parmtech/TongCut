# Motion tracking + layer attach, custom-shape mask, brush cutout

Blueprint §5 (overlay): motion tracking (point/object track, layer
attach), masks (custom shape), cutout manual brush. Classic CV
only — AI cutout/tracking remains skipped per owner direction.

## Motion tracking + layer attach

- Engine: normalised cross-correlation (NCC) template matching in
  `packages/tongcut_track/lib/src/cv_tracker.dart` (pure Dart, no
  model). Velocity prediction, sub-pixel parabolic refinement,
  guarded template update (only on confident frames), object mode
  also searches scale. Rotation is **not** estimated by translation
  search; follow-rotation applies to corrected/point-pair tracks.
- Flow: select an overlay/text/sticker layer → Effects > Motion
  tracking → seed point (or object rectangle) at the layer start →
  Track + attach. The editor samples luma frames from the base clip
  through the media gateway (≤15 samples/s, ≤300 samples, rate
  stated in status), tracks, and stores the track on the layer clip
  (`motionAttach` property) as one undoable write; PiP/blend clear
  in the same write because the track owns placement.
- Confidence is honest: occluded/flat/low-NCC samples hold the
  predicted position, report low confidence, surface as
  low-confidence spans in the sheet and as an export warning.
  A flat seed patch refuses with the reason. Manual correction at
  the playhead stores a correction keyframe that survives re-track.
- Preview = export: preview evaluates the stored track at the
  playhead (overlay outline at tracked centre, text/shape sticker
  painted at tracked centre with follow-scale); export compiles
  the same samples to piecewise-linear FFmpeg expressions
  (overlay x/y + scale + rotation, drawtext x/y + fontsize,
  shape-sticker overlay x/y + scale/rotation). Unreadable attach
  data, attach+PiP/blend, attach+keyframed placement, and
  follow-rotation on drawtext text refuse export honestly.
- Limits: template matching assumes the patch keeps its
  appearance; heavy occlusion, motion blur, lighting change or
  out-of-plane rotation drop confidence. Very fast motion between
  sampled frames can leave the search window. Real-footage
  tracking quality on device: NOT RUN.

## Custom-shape (polygon) mask

- `PolygonMask` in `tongcut_colour`: user-tapped points (3–64),
  even-odd inside test, exact signed distance to nearest edge,
  smoothstep feather, invert. The FFmpeg `geq` expression
  implements the identical math (crossing parity via
  `mod(sum,2)`), so preview (labelled FFmpeg graph still — the
  fixed GPU shader cannot carry polygon uniforms) = export.
- Effects sheet: Mask > polygon → Edit shape points opens the
  tap-to-add-points canvas (undo point / clear / apply, one
  undoable commit).

## Brush cutout (manual, no AI)

- `BrushMask`: keep strokes cut the subject out (unpainted areas
  removed), erase strokes punch holes (erase-only starts from the
  whole frame), strokes apply in order with the same smoothstep
  feather in the Dart reference and the `geq` expression.
- Effects sheet: Mask > brush → Edit brush strokes opens the paint
  canvas (keep/erase, brush size, undo stroke / clear / apply).
  Strokes are simplified on capture so stored JSON and the geq
  expression stay bounded; geq is per-pixel CPU and slow on long
  clips (documented mask caveat, unchanged).

## Verification (this slice)

- `tongcut_colour` 64/64 (495 assertions), `tongcut_track` 32/32
  (340), `tongcut_render` 114/114 (440) — package suites incl.
  synthetic moving-target point/object tracking, occlusion
  low-confidence, polygon/brush alpha + JSON + geq expressions.
- App `motion_tracking_test.dart` 9/9 incl. real-FFmpeg proof:
  synthetic moving target tracked through the controller
  (mean confidence > 60%, follows known motion, undo/redo), blue
  overlay exported onto the tracked centre (pixel check), and
  polygon + brush mask export pixels (inside/painted vs
  outside/erased/unpainted). Distro FFmpeg locally, pinned LGPL
  in CI.
- Screenshots from code (headless, synthetic):
  `tongcut-motion-tracking-phone-from-code.png`,
  `tongcut-mask-editor-phone-from-code.png`.
- Device / real-footage tracking / screen-reader: NOT RUN.
