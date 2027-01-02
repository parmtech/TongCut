# TongCut — classic-CV body segmentation, cutouts, body reshape (slice I)

Blueprint rows 3.8 / 4.2 / 4.3 / 4.4 / 4.5 / 8.9. **No AI, no
model, no network**: pure-Dart classic computer vision in
`packages/tongcut_beauty` (`body_segmentation.dart`,
`body_reshape.dart`), on-device only. Real-face, real-footage
and real-device quality are **NOT RUN**; proof is synthetic
fixtures with exact ground truth (IoU measured, not eyeballed).

## Segmentation (`segmentBodyClassicCv`)

GrabCut-like iterated refinement on a bounded grid (longest
side 192 by default):

1. Seeds — frame border and background-model matches are sure
   background; strong change pixels and the core of a subject
   seed ellipse (from the detected face box via
   `bodySeedFromFaceBox`, or auto-estimated from changed-pixel
   distribution when no face seed exists) are sure foreground.
2. Background model — per-pixel median of reference frames
   (video pre-render samples up to seven frames across the
   clip); previous frame gives frame-difference motion.
   Motion is down-weighted when a background model exists
   (it also lights the vacated ghost), and a background-model
   match inside the seed ellipse is weak evidence only (the
   median is contaminated wherever a slow subject sat in most
   reference frames — locking those pixels out amputates
   limbs).
3. Iteration — foreground/background colour models (smoothed
   4-bit/channel histograms + diagonal Gaussians) re-estimated
   from the current labelling, then iterated-conditional-modes
   label updates minimising unary colour/motion/seed cost plus
   a contrast-sensitive Potts smoothness term. Sure seeds
   never flip.
4. Cleanup — seeded/hinted components kept (a head separated
   by a neck gap survives), holes filled, alpha feathered at
   full resolution. Confidence is reported with evidence
   ceilings (seed-only ≤ 0.75, motion-only ≤ 0.86, auto-seed
   ≤ 0.92, no evidence ≤ 0.30 and not usable).

Honest limits, labelled in UI/notes: this finds "the subject
that differs from the background / moves / sits in the seed
region", not a body-understanding mask. It degrades when
clothing matches the background, the camera pans, people
overlap, or the subject touches the frame border. Below the
usable-confidence threshold callers refuse/label instead of
presenting a cutout.

Synthetic moving-subject fixture (`syntheticMovingSubjectFrame`,
exact ground truth): background+previous+face-seed IoU
0.91–0.95 across the traverse, face-seed-only 0.84–0.94,
background-only (auto-seed) 0.68–0.81, no-evidence centre
prior confidence capped at 0.30 / not usable. Numbers are
asserted in `packages/tongcut_beauty/test/run_slice_i_tests.dart`
with floors below the measured values; they prove the
algorithm on the fixture, not real footage.

## Cutout body effects (3.8)

Three presets — Cutout backdrop blur / colour pop /
silhouette — driven by the mask (`applyBodyCutoutEffect`).
No FFmpeg fragment can segment, so they render frame by
frame in export pre-render (`body_cutout_prerender.dart`,
base clip only, 3,600-frame cap labelled) and the planner
strips them only for pre-rendered clips; any other clip
(overlay/range/over-cap/all-frames-low-confidence) refuses
the export naming the effect. Low-confidence frames pass
through unchanged and are counted in warnings. Preview does
not show cutouts; the layer detail labels them
`[export-prerender]` and the sheet says so. The older
edge/motion/centre body looks are unchanged and still
labelled as what they are.

## Body reshape rendered (4.3, shared 4.4/8.9 path)

The body sliders (slim/waist/shoulders/hips/leg length/head
size) now warp in the one shared `applyBeautyToFrame` path —
clip panel preview, photo preview/export (incl. collage) and
video export pre-render — so preview = export by
construction. Proportions are a face-box + mask-box prior
(no body landmarks): inverse-mapped horizontal pull toward
the body axis with Gaussian bands per parameter, vertical
leg stretch below the hips, radial head shrink; pull is
gated by a dilated mask-influence field so distant
background is untouched and the silhouette edge samples real
background. Positive strength = narrower / longer legs /
smaller head. Multi-face: largest subject only, labelled.
No face + no reference frames, or low segmentation
confidence: refused labelled, pixels unchanged. Body-only
settings render in export even when the face detector is
unavailable (background/motion segmentation); face/skin/
makeup settings keep the saved-not-applied behaviour.
Lighting-adaptive strength scaling (slice G) now includes
the body category. Applied/not-rendered frame counts are
export warnings; the panel note states the approximation.

## Metrics capture + fps (4.5)

- `tools/beauty_metrics_pcap_check.py` hardened: DNS over
  TCP, IPv6 extension headers, double VLAN, IPv4 fragments,
  TCP stream reassembly (split ClientHello SNI / HTTP Host /
  TCP-DNS cannot hide), analytics endpoints
  (app-measurement.com, google-analytics.com) forbidden, and
  `--allow-empty` for externally-verified captures only
  (macOS job: tcpdump liveness + probe marker checked first;
  a perfectly blocked app can produce zero filtered packets).
  Self-test covers each case.
- `beauty-metrics-capture.yml`: probe file in trigger paths,
  model SHA-256 verified inside the release APK and macOS
  bundle (not just presence), macOS binary resolved via
  `CFBundleExecutable`, network-server entitlement refused,
  Android capture requires the two new body FPS workloads.
  The workflow itself is still only proven when it runs
  green in CI; macOS/Android release capture remains
  NOT RUN until then. Windows block not proven / iOS no
  block disclosures unchanged.
- FPS harness: body-reshape and segmentation+cutout
  workloads (IoU printed with timing) in the package tool
  and the app integration test; stats gain p99/min/max and
  over-30fps-budget frame count. The metrics probe also
  exercises segmentation+reshape inside the capture window
  and records applied/confidence/IoU in its marker.
  Synthetic/emulator numbers are labelled as such;
  real-device fps NOT RUN.

## Remaining gaps (per row)

- 3.8: mask is classic-CV approximation (above); cutouts
  base-clip export only, preview labelled not shown;
  real-footage/device NOT RUN.
- 4.2: pipeline math synthetic-proven incl. body warp;
  GPU shader body warp not implemented (CPU path is the
  preview/export path); real face/device NOT RUN.
- 4.3: body reshape rendered preview+export; real-face/
  device proof NOT RUN; seated/profile/occluded subjects
  warp imperfectly or refuse labelled.
- 4.4 / 8.9: photo beauty incl. body reshape rendered via
  shared path; real-face/device NOT RUN.
- 4.5: capture workflow correctness improved + checker
  self-tested; macOS/Android release capture NOT RUN until
  the workflow runs green; Windows/iOS disclosure stands;
  real-device fps NOT RUN.
