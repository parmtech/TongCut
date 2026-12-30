# MediaPipe Face Landmarker — bundled model notices

Bundled file: `assets/mediapipe/face_landmarker.task`
(float16 v1, 3,758,596 bytes,
SHA-256 `64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`).
The model file is not committed to git (the repo upload path
rejects the 3.7 MB blob); it is fetched at build time from
Google's storage
(https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task)
by `tools/fetch_beauty_model.py`, which verifies exact size +
SHA-256 and fails closed on mismatch, then bundled into the app
as this asset. The app re-verifies size + SHA-256 before first
inference and fails closed (beauty labelled unavailable) on
mismatch. The model is never downloaded at runtime.

The bundle contains Google's BlazeFace short-range detector, Face
Mesh V2 landmark model and Blendshape V2 model. Code and weights
are Apache-2.0 per Google's model cards (Face Mesh V2, BlazeFace
short-range, Blendshape V2); the full Apache-2.0 text ships beside
this file as `APACHE-2.0.txt`. Runtime: Google's official
`mediapipe_vision` Flutter package (Apache-2.0), pinned in
pubspec.lock; its third-party notices ship with the package.

## MediaPipe Tasks Privacy Notice (summary, Google, 2026-06-05)

Processing of input data (images/video) takes place on device and
MediaPipe does not send that input data to Google servers.
MediaPipe Tasks APIs send metrics about the performance and
utilization of the APIs in your app to Google, used to measure
performance and usage and to debug, maintain and improve MediaPipe
Tasks. Full text: the NOTICE file in the `mediapipe_vision`
package. TongCut exposes no opt-out because MediaPipe offers none;
the owner accepted the metrics 2026-12-29. Mitigations: TongCut
declares no INTERNET permission on Android and no macOS
network-client entitlement, and never downloads models at runtime.
