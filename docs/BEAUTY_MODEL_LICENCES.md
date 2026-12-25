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
