# TongCut release checklist — cross-platform

Updated 2026-12-27 against main `19c13d52` (PR #123 audio
depth 2 merged; since the ~62% recount at `dabae11a`: canvas
depth #118, timeline completeness #121, shader-preview
parity #122, audio depth 2 #123 — host/CI evidence only,
device/store unchanged; #119/#120 earn no credit; 0 open PRs
at this refresh; honest overall ~64%, docs/STATUS.md).
TongCut is a cross-platform Flutter app (Android, iPhone/iPad,
Windows, Mac, Linux), own code and own assets only, AI skipped
for now. **No signed production build exists for any platform,
nothing has been submitted to any store, no beta has been
distributed, and the dispatch-only `release-builds.yml` has
never been run as a release build.** A box is checked only
where the stated evidence exists; everything else stays
unchecked until the run that proves it is recorded
(docs/STATUS.md is the truth record, docs/DEVICE_MATRIX.md the
device evidence, docs/FEATURE_MATRIX.md per-feature state).

Owner readiness already confirmed: Apple Developer account,
Android developer account, and a Mac. Accounts are not the
blocker; the unchecked execution below is. Signing secrets,
keystores, certificates and passwords never enter the repo —
only the secret *names* below. **Every store submission,
notarization upload and signed production build happens only
on the owner's explicit go-ahead, per store/platform.**

## What is already prepared (config evidence only)

- [x] Manual-only `release-builds.yml` (platform + build_name +
  build_number inputs) fails closed when signing secrets are
  absent; it uploads CI artefacts for owner inspection and
  never submits to a store.
- [x] Release-config validator passes (660 passed / 0 failed at
  the packaging slice, incl. planted-secret negative test and
  static gates on desktop + iOS FFmpeg staging/require/verify/
  licence steps and macOS pinned deps) — config evidence only.
- [x] CI builds exist for Linux, Android (debug APK + arm64
  bundled-FFmpeg APK), Windows (unsigned), macOS (unsigned)
  and iOS (`--no-codesign`), plus Android emulator (incl. N6
  e2e edit→export) and iOS simulator plumbing proof, and
  in-bundle bundled-FFmpeg verification on all three desktops
  (N2/N5a). Build/emulator/simulator evidence only.
- [x] Desktop release jobs in `release-builds.yml` stage the
  pinned LGPL FFmpeg, build with
  `TONGCUT_REQUIRE_BUNDLED_FFMPEG=true` (fail closed) and
  verify in-bundle binaries before packaging; macOS/Windows
  artefacts stay labelled UNSIGNED.
- [x] Listing/privacy drafts exist (`release/store/`,
  docs/STORE_LISTINGS.md, docs/PRIVACY.md, release/SIGNING.md,
  docs/RELEASE.md); own-pack licence manifest complete
  (148 own assets, SHA-256, MIT, no UNKNOWN) and OFL font
  licences bundled in-app; no CapCut code or assets.

## CI secret names (values owner-set in GitHub secrets / vault)

Names only — never commit values. Local equivalents:
`apps/tongcut/android/key.properties` (from
`key.properties.example`, git-ignored) or env
`TONGCUT_KEYSTORE_PATH` / `TONGCUT_KEYSTORE_PASSWORD` /
`TONGCUT_KEY_ALIAS` / `TONGCUT_KEY_PASSWORD`;
`apps/tongcut/ios/ExportOptions.plist` and
`apps/tongcut/macos/ExportOptions.plist` (from the committed
`.example` files, git-ignored).

| Secret name | Platform | What it is |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64` | Android | Base64 of upload keystore `.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | Android | Keystore password |
| `ANDROID_KEY_ALIAS` | Android | Key alias |
| `ANDROID_KEY_PASSWORD` | Android | Key password |
| `APPLE_TEAM_ID` | iOS/macOS | Apple Developer Team ID |
| `APPLE_CERTIFICATE_BASE64` | iOS/macOS | Base64 of distribution `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | iOS/macOS | `.p12` password |
| `APPLE_PROVISIONING_PROFILE_BASE64` | iOS | Base64 of App Store `.mobileprovision` |
| `WINDOWS_CERT_BASE64` | Windows | Base64 of code-signing `.pfx` (optional until cert exists) |
| `WINDOWS_CERT_PASSWORD` | Windows | `.pfx` password |

Not yet defined (needed before those routes can run):
App Store Connect API key for notarization/TestFlight upload
(owner vault / CI secret, name to be chosen when added);
Linux GPG signing key if AppImage/Flatpak signing is chosen.

## Code and CI gate (per release candidate)

- [ ] Release candidate cut from a named commit with CI green
  on that exact head (all check-runs success, tally recorded).
  Current main `19c13d52` is not a release candidate.
- [ ] Version/build numbers bumped consistently on every
  platform (pubspec is still `1.0.0+1`; release workflow takes
  build_name/build_number inputs — never reuse an uploaded
  build number); changelog written from merged PRs.
- [ ] Bundled-FFmpeg proof on clean machines with no system
  FFmpeg, per desktop OS: install → launch GUI → import →
  preview → export (CI proves in-bundle binaries only).
- [x] iOS release job stages the iOS FFmpeg XCFrameworks like
  `ios-ffmpeg.yml` does (packaging slice: fetch-verify,
  device+simulator LGPL build, `stage-ios.sh`, IPA built with
  `TONGCUT_REQUIRE_BUNDLED_FFMPEG=1`, frameworks + licence
  verified inside the IPA; validator gates it statically). The
  workflow is still dispatch-only and has NOT RUN as a signed
  release build — that run, with owner secrets, is the signing
  gate below.
- [x] macOS pinned dependency bundle completed
  (libopenh264/kvazaar/libvpx/SVT-AV1/Opus/MP3/libass/dav1d/
  webp built from `DEPS_PIN.txt` by `build-deps-macos.sh`,
  host arch; `flutter-ci.yml` + release macOS job verify
  `libopenh264` and `h264_videotoolbox` in-bundle encodes).
  Universal arm64+x86_64 bundle remains open (cross build +
  lipo not built); the reduced native+VideoToolbox-only build
  is CI proof only and must not ship.
- [ ] Shipping FFmpeg/deps source-built at the `DEPS_PIN.txt`
  pins (17 deps, version + URL + SHA-256, zero TODO) on every
  platform (Linux deps still come from CI distro packages),
  licence gate green on the shipped binaries; codec patent
  licensing reviewed by owner/counsel.
- [x] Known bug fixed: scale-only keyframes now shrink the
  exported picture (#108, pixel proof; device run NOT RUN).

## Signing (none done yet)

- [ ] Android: upload keystore created once by owner and backed
  up encrypted outside the repo, Play App Signing enrolled,
  package name `au.parmtech.tongcut` confirmed final, secrets
  above set, signed AAB built via `release-builds.yml`
  (android) and verified (`apksigner`/bundletool), installed
  on a real device.
- [ ] iOS: App ID/bundle ID final, distribution certificate +
  App Store provisioning profile, App Store Connect app
  record, secrets above set (or build on owner's Mac), signed
  IPA/archive built; TestFlight upload only on owner go-ahead.
- [ ] macOS: route decided (Mac App Store vs Developer ID
  notarized DMG vs both). CI macOS job is UNSIGNED by design;
  signed route is `release/macos/package-dmg.sh` on the
  owner's Mac (Developer ID + hardened runtime + notarization
  + stapling, nested FFmpeg binaries signed inside-out),
  verified with `spctl`/`codesign` on a clean Mac.
- [ ] Windows: route decided — Microsoft Store MSIX (account
  not yet confirmed; Store signs) vs direct installer with OV/
  EV certificate (`WINDOWS_CERT_*` secrets; CI then signs
  `tongcut.exe` + bundled `ffmpeg.exe`/`ffprobe.exe`, bundled
  DLL signing still to be added). Inno Setup script
  (`release/windows/tongcut.iss`) exists, unsigned today.
  Signed package install + SmartScreen checked on clean
  Windows.
- [ ] Linux: channel decided (tarball / AppImage / Flatpak-
  Flathub; Flathub account not yet confirmed; manifest,
  .desktop and metainfo exist), GPG/checksum story decided,
  artefact verified on clean Debian/Ubuntu + Fedora-family
  systems (Wayland + X11).

## Real-device gate (all NOT RUN today)

- [ ] Every device class in docs/DEVICE_MATRIX.md flipped from
  NOT RUN only by a dated smoke record (device, OS, build,
  tester, per-line pass/fail) via docs/DEVICE_SMOKE.md:
  low-end Android, mid/flagship Android, Android tablet/
  foldable, iPhone, iPad, Windows, Mac Apple Silicon, Mac
  Intel, Linux desktop.
- [ ] Per device: offline install/launch, import own
  video/photo/audio, trim/split/reorder, colour/motion/
  captions/audio-depth/effects tools, decoder-texture preview
  (Android identity graph) + effected still preview, 1080p
  export played in the platform player with audio sync
  checked, kill/relaunch draft recovery.
- [ ] Mobile specifics on hardware: picker by hand, gallery/
  Photos publish (incl. GIF/MP3/WAV), drafts in app-support
  storage survive relaunch, photo export lands in gallery/
  Photos, voiceover microphone capture + permission flow,
  language persistence.
- [ ] Hardware encoders proven by trial encode on real GPUs
  (MediaCodec, VideoToolbox incl. HEVC end-to-end, MF/NVENC/
  QSV/AMF, VAAPI) — listing an encoder is not proof.
- [ ] Performance gates measured per device class: preview
  fps, 1080p/4K export time, peak memory, thermal on a
  5+ minute 1080p project, low-end proxy smoothness.
- [ ] Beauty on a real face (only after the landmark-model
  bundling decision below): model bundled with hash + notices,
  applied in preview and export, before/after and fps
  recorded. Until then beauty must not be advertised as
  applied to user footage.

## Beauty model decision (owner approval pending)

- [ ] Owner approves **MediaPipe Face Landmarker**
  (`face_landmarker.task` float16 v1, ~3.8 MB, 478 points,
  Apache-2.0 code + weights) via `mediapipe_vision`, bundled
  at build time pinned by SHA-256 with model cards + Apache-2.0
  notices archived in-repo — recommended in
  docs/BEAUTY_MODEL_LICENCES.md, **not bundled today**; the L3
  adapter stays fail-closed until approval. Rejected options
  (dlib/InsightFace non-commercial weights, face-api.js/OpenCV
  LBF unclear, ML Kit/Apple Vision not five-platform) stay
  rejected unless the owner buys/decides otherwise.
- [ ] Owner accepts 478-point topology, beauty platform floors
  (Android API 28+, macOS 14+ Apple Silicon) and whether
  beauty is feature-gated or raises the app floor, and the
  store/privacy disclosure (on-device only, no upload, no
  identification).

## Accessibility and localisation

- [ ] Screen-reader traversal recorded on devices (TalkBack,
  VoiceOver, Narrator, Orca), incl. PA/HI: home + editor
  reachable controls announced — checklist exists, traversal
  NOT RUN.
- [ ] Large-text and touch-target behaviour checked on phone,
  tablet and desktop sizes.
- [ ] EN/PA/HI coverage completed (labels without catalog keys
  still English) and native-speaker reviewed before any
  language is advertised.

## Store, privacy and legal

- [ ] Store listings finalised from the drafts (Play, App
  Store, Microsoft, Linux): real screenshots per required
  size from the actual app on devices (headless design
  renders are not store screenshots), descriptions matching
  docs/FEATURE_MATRIX.md — no feature claimed beyond its
  wired/model-only/NOT RUN state, beauty not advertised as
  applied until it is.
- [ ] Privacy policy published at a stable public URL; support
  email/website live.
- [ ] Data-safety (Play) and privacy-label (App Store) forms
  finalised against the real signed build, incl. bundled
  privacy manifests, microphone usage (voiceover), and every
  third-party SDK/model actually shipped.
- [ ] Age ratings completed per store; export-compliance
  answer confirmed.
- [ ] Pricing / in-app-purchase decision made by the owner and
  reflected identically in every listing.
- [ ] Licence audit repeated on the exact release artefact for
  anything beyond the starter pack/fonts (models, music,
  LUTs, stickers) before submission.

## Beta and release decision

- [ ] Beta distributed through store channels (Play internal
  track, TestFlight, and desktop equivalents) only on owner
  go-ahead, installed from those channels on real devices;
  beta matrix in docs/BETA.md filled with dated records
  (13 classes, all NOT RUN today).
- [ ] Crash/issue triage from beta closed or explicitly waived
  by the owner with the waiver recorded.
- [ ] Rollback plan per platform (previous signed artefact
  kept, store halt/rollback steps written down); artefact
  SHA-256 + commit + signing identity name recorded per build.
- [ ] Owner go/no-go recorded against this checklist with every
  remaining unchecked box named; no "ready" claim while
  device, signing or store boxes above are unchecked.
