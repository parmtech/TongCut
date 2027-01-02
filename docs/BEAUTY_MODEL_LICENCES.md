# TongCut — Face landmark model licence evaluation (K3, 2026-12-26)

Desk research for the beauty landmark model decision. **No model is
bundled by this change.** A model lands only after the owner
approves the recommendation below and its licence record (exact
file, version, SHA-256, licence text, notices) is committed with
it, per `AGENTS.md`. This is a licence screening, not legal advice.

## Requirement (from `packages/tongcut_beauty`)

Permissive licence (Apache-2.0 / MIT / BSD class) for **both code
and weights**, weights redistributable inside a commercial binary,
fully on-device (no cloud, no photo upload), dense landmarks
(current abstraction: 468 points), all five platforms (Android,
iOS, Windows, macOS, Linux) with one topology.

## Candidates

| Candidate | Points | Code licence | Weights licence | Platforms | Verdict |
|---|---|---|---|---|---|
| **MediaPipe Face Landmarker** (BlazeFace + Face Mesh V2 + Blendshape V2, `face_landmarker.task` float16 v1, ~3.8 MB) | 478 (468 mesh + 10 iris) | Apache-2.0 (MediaPipe / `mediapipe_vision` Flutter package) | Apache-2.0 per Google's model cards (Face Mesh V2, BlazeFace short-range, Blendshape V2) | Android, iOS, macOS (Apple Silicon), Linux, Windows, web via Google's official Flutter package | **Recommended, pending owner approval** |
| MediaPipe legacy Face Mesh (`face_landmark.tflite`) | 468 | Apache-2.0 | Apache-2.0 per model card | TFLite anywhere, but legacy path; detector is a separate model and there is no maintained Flutter runtime for it | Fallback only; superseded by Face Landmarker |
| dlib `shape_predictor_68_face_landmarks.dat` | 68 | Boost | **Non-commercial**: trained on iBUG 300-W; dlib's own docs say the dataset licence excludes commercial use and to contact Imperial College London | Any (C++) | **Reject** — weights not commercially redistributable |
| InsightFace alignment models (2d106 / 3d68 in buffalo/antelope packs) | 106 / 68 | MIT | **Non-commercial research only** for all provided pretrained models; commercial use needs a separate paid licence from InsightFace | Any (ONNX) | **Reject** unless owner buys a commercial licence |
| face-api.js FaceLandmark68Net | 68 | MIT | **Unclear**: no weights licence statement; landmark net is reported trained on iBUG 300-W, whose terms exclude commercial use | JS/TF.js | **Reject** — unclear weights licence |
| OpenCV Facemark LBF (`lbfmodel.yaml`) | 68 | Apache-2.0 / BSD (opencv_contrib) | **Unclear**: the only pretrained model is hosted in a contributor's GSoC repo with no weights licence or training-data terms | Any (C++) | **Reject** — unclear weights licence, dated quality |
| Google ML Kit Face Detection / Face Mesh (beta) | 133 contours / 468 mesh (Android beta) | Proprietary Google SDK terms (free) | No weights redistribution; SDK-only | Android + iOS only (mesh: Android beta); no Windows/macOS/Linux | **Reject** as sole provider — breaks 5-platform rule |
| Apple Vision `VNDetectFaceLandmarksRequest` | ~76 | Proprietary OS framework | No weights; OS-provided | iOS/macOS only | **Reject** as sole provider — breaks 5-platform rule, divergent topology |
| OpenCV YuNet detector | 5 | MIT | MIT | Any | Insufficient: 5 points cannot drive reshape/makeup |

## Recommendation

Adopt **MediaPipe Face Landmarker via Google's official
`mediapipe_vision` Flutter package**, bundled at build time (model
pinned by version + SHA-256, never downloaded at runtime — the app
stays offline-first). It is the only candidate that is permissive
in code *and* weights, dense (478 points), on-device, and
maintained for all five TongCut platforms from one Dart API.

Known integration facts (from Google's setup guide, to re-verify
in the integration spike): Flutter 3.44+ (local toolchain is
3.50.4), Android API 28+, iOS 15+ (already TongCut's floor),
macOS 14+ on Apple Silicon, Linux x64/arm64, Windows x64/arm64.
The `.task` bundle's SHA-256 as published by mirrors is
`64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`
— the bundling change must download from Google's own storage,
recompute the hash, and archive the three model cards + Apache-2.0
text in the repo before the model lands.

## Owner decision needed

1. **Approve bundling** MediaPipe Face Landmarker +
   `mediapipe_vision` (adds ~3.8 MB model plus a native runtime
   per platform; Apache-2.0 notices ship in-app).
2. **Accept the 478-point topology**: adapt `FaceLandmarkSet`
   (468 → 478, iris points become anchors) and fill
   `LandmarkTopology` from MediaPipe's documented indices. The
   synthetic fixture stays test-only; its indices must never be
   used with the real model.
3. **Accept platform floors for beauty**: Android API 28+ and
   macOS 14+ Apple Silicon. The integration spike must verify
   whether these raise the whole app's floor or beauty can be
   feature-gated honestly on older/Intel machines (blueprint rule:
   feature present everywhere, quality scales — a hard gate needs
   an explicit owner exception).
4. **Store/privacy wording**: on-device only, no upload, no
   identification; face-landmark processing disclosed in store
   privacy labels.

Until then: beauty UI ships with a labelled synthetic CPU-reference
preview, settings save per clip, and export warns that beauty is
not applied yet. No unclear-licence model is bundled.

## L3 status (2026-12-26): fail-closed adapter landed, model still not bundled

Exact blocker: items 1-4 above are owner decisions that have not
been given, so downloading/bundling `face_landmarker.task` and adding
the `mediapipe_vision` native runtime (which raises beauty platform
floors) would pre-empt them. L3 therefore landed everything provable
without the model, in `packages/tongcut_beauty/lib/src/mediapipe_adapter.dart`:

- Licence record for the exact bundle above (file, float16 v1,
  3,758,596 bytes, SHA-256 as published, Apache-2.0 code + weights,
  `bundled: false`).
- `evaluateLandmarkModelGate()`: refuses inference until owner
  approval, bundling, SHA-256 verification, in-app notices and
  platform-floor acceptance are all recorded; the provider throws
  with the blocker list and never substitutes synthetic landmarks.
- Documented 478-point topology mapped to TongCut regions/anchors
  (image-left convention) and strict raw-output validation +
  conversion to the existing 468-point pipeline set, iris centres
  retained separately.
- Synthetic 478-point fixture proving adapter -> topology -> CPU
  retouch/reshape/makeup end to end (`run_landmark_adapter_tests.dart`).

Remaining to bundle, once approved: download from Google's storage,
recompute SHA-256, archive model cards + Apache-2.0 text, add
`mediapipe_vision` + build-time model bundling in the app layer,
implement the detector callback, verify feature-gating on
Android <28 / Intel macOS, then real-face + device proof. Real
inference, real face and device runs remain NOT RUN.

## Sources (read 2026-12-26)

- MediaPipe Face Landmarker:
  https://developers.google.com/edge/mediapipe/solutions/vision/face_landmarker
- MediaPipe Tasks Flutter setup (platforms/floors):
  https://developers.google.com/edge/mediapipe/solutions/setup_flutter
- `mediapipe_vision` package: https://pub.dev/packages/mediapipe_vision
- flutter-mediapipe repo (Apache-2.0):
  https://github.com/google/flutter-mediapipe
- Face Landmarker bundle contents/hashes (mirror of Google's
  bundle + model cards):
  https://huggingface.co/litert-community/MediaPipe-FaceLandmarker
- dlib 68-point model commercial restriction:
  https://dlib.net/face_landmark_detection.py.html
- InsightFace code MIT / models non-commercial:
  https://github.com/deepinsight/insightface
- face-api.js licence discussion:
  https://github.com/justadudewhohacks/face-api.js/issues/338
- OpenCV Facemark tutorial (pretrained model link):
  https://docs.opencv.org/5.x/tutorials_contrib/face/facemark_usage/facemark_usage.html
- ML Kit Flutter plugin (mobile-only):
  https://pub.dev/packages/google_mlkit_face_detection/versions/0.12.0

## Slice 18 status (2026-12-29): owner approved, model bundled + wired

Owner decision recorded 2026-12-29: MediaPipe Face Landmarker
approved for beauty; Google usage metrics acceptable to the
owner, disable if possible; integration/device proof pending.

What landed:

- Model identity pinned: `face_landmarker.task` float16 v1 from
  Google's own storage
  (`storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task`),
  3,758,596 bytes, SHA-256 recomputed =
  `64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`
  (matches the record above). The model file is **not committed
  to git**: the upload path used for this repo rejects the 3.7 MB
  blob (HTTP 500 on blob upload), so -- same pattern as the
  pinned FFmpeg deps -- it is fetched at build time by
  `tools/fetch_beauty_model.py` (stdlib-only, cross-platform;
  `--check` verifies only, `--from-file` installs a local copy
  for offline builds), which verifies exact size + SHA-256,
  fails closed on mismatch, and is a no-op when a valid copy is
  already present. The fetched file is git-ignored and placed at
  `apps/tongcut/assets/mediapipe/face_landmarker.task`, where
  Flutter bundles it into the app; every CI job that
  analyzes/tests/builds the app runs the fetch first. Apache-2.0
  text + model/privacy notices are committed in
  `assets/mediapipe/licences/`; in-app notice in Settings >
  About, metrics disclosure in Settings > Privacy. The app
  re-verifies size + SHA-256 before first inference and fails
  closed (labelled unavailable) on mismatch, so the pin is
  checked twice: at fetch time and in-app. Runtime downloads
  are disabled (`ModelStore.allowDownloads = false`, model bytes
  passed explicitly); the app is offline at runtime -- only
  building/testing needs the one pinned fetch.
- Runtime: `mediapipe_vision` ^0.7.0 (Google official, Apache-2.0),
  hooks limited to `face_landmarker` task/model. No metrics
  opt-out API exists in the SDK (checked 0.7.0 API + NOTICE).
  Slice 20 (desktop metrics block, below) adds the in-process
  dead-proxy block on desktop to the structural mitigations
  (no INTERNET permission on Android, no macOS network-client
  entitlement). Windows runtime may wait for a usage-log upload
  on dispose (upstream README) — with the proxy block applied
  that upload has nowhere to go; owner accepted metrics where
  they cannot be blocked (iOS); disclosed here and in-app.
- Platform floors feature-gated, app floor unchanged: Android
  API 28+, iOS 15+ (app floor 16), macOS 14+ Apple Silicon,
  Linux/Windows x64/arm64. Known-below-floor gates in
  `beautyPlatformEligibility`; otherwise runtime refusal is
  caught and beauty is labelled saved-not-applied.
- Wiring: one application path (`applyBeautyToFrame`) for clip
  panel preview (real extracted frame), photo preview/export
  (incl. collage cells) and video export pre-render (frame
  sequence, 3,600-frame cap per clip labelled, no-face frames
  unchanged and counted). Confidence recorded as the 0.5
  detection/presence threshold floor (runtime emits no per-face
  score). Body reshape remains not rendered (labelled). (Superseded by slice I: rendered via classic-CV segmentation, no body model — `docs/BODY_SEGMENTATION_RESHAPE.md`.)
- NOT RUN: real model inference on a real face, topology
  verification against live output, any device run, store
  privacy-label submission. Synthetic-fixture tests only.

## Slice 20 status: desktop metrics block + capture record

Owner direction (2026-12-29): block Google usage metrics first,
verify, disclose what cannot be blocked. A parallel slice-18
worker verified a desktop block locally (alternate beauty
implementation, not landed wholesale); slice 20 extracts only
that mechanism and adapts it onto the landed slice-18 code.

Mechanism (`blockMediaPipeMetricsOnDesktop` in
`apps/tongcut/lib/beauty/face_landmarker_service.dart`, called
in `_ensureTask` before `FaceLandmarker.create`): on desktop
(Linux/Windows/macOS) the app sets its own process proxy
environment (`https_proxy`/`http_proxy`/`HTTPS_PROXY`/
`HTTP_PROXY`/`ALL_PROXY`/`all_proxy`) to the dead loopback
address `http://127.0.0.1:9` via libc `setenv` (POSIX) /
`_putenv_s` (Windows), clearing `no_proxy`/`NO_PROXY` so a
pre-existing bypass list cannot route the metrics host around
it. TongCut has no network features, so nothing else in the
process needs a proxy. Libc return codes are checked; where
the proxy block is the only block (Linux/Windows) and it
cannot be applied, beauty fails closed with a labelled reason
instead of starting the runtime unblocked. On macOS the
sandbox (no network-client entitlement) is the primary block
and the proxy block is belt-and-braces.

Per-platform metrics status (honest):

- Android: blocked — no INTERNET permission (merged-manifest
  check on the release AAB still required before submission).
- macOS: blocked — sandbox has no network-client entitlement,
  plus the desktop proxy block. Capture NOT RUN on macOS.
- Linux: blocked by the proxy mechanism, verified by network
  capture on a Linux test build (2026-12-29; record in
  `docs/BEAUTY_METRICS_CAPTURE.md`).
- Windows: same proxy mechanism via `_putenv_s`; capture
  verification NOT RUN (needs a Windows build/host). Until
  verified, do not claim Windows metrics are proven blocked —
  the mechanism is in place and fails closed if it cannot be
  applied, but egress proof is pending.
- iOS: no equivalent block exists; metrics may be sent to
  Google when beauty is used. Disclosed in `docs/PRIVACY.md`
  and in-app; Apple privacy labels must not declare "Data Not
  Collected" while this stands.

Do not claim "nothing leaves the device" on any platform.
Recount unchanged by this slice (no feature row moves).
