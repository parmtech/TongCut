# TongCut release checklist — cross-platform

Updated 2026-12-26 against main `55974f38`. This replaces the
legacy Android-alpha checklist. TongCut is a cross-platform
Flutter app (Android, iPhone/iPad, Windows, Mac, Linux), own code
and own assets only, AI skipped for now. **No signed production
build exists for any platform, nothing has been submitted to any
store, and no beta has been distributed.** A box is checked only
where the stated evidence exists; everything else stays unchecked
until the run that proves it is recorded (docs/STATUS.md is the
truth record, docs/DEVICE_MATRIX.md the device evidence).

Owner readiness already confirmed: Apple Developer account,
Android developer account, and a Mac. Accounts are not the
blocker; the unchecked execution below is. Signing secrets,
keystores, certificates and passwords never enter the repo.

## Code and CI gate (per release candidate)

- [x] Manual-only `release-builds.yml` exists and fails closed
  when signing secrets are absent; it never submits to a store.
- [x] Release-config validator passes (137/137, incl.
  planted-secret negative test) — config evidence only.
- [x] CI builds exist for Linux, Android (debug APK + arm64
  bundled-FFmpeg APK), Windows (unsigned), macOS (unsigned) and
  iOS (`--no-codesign`), plus Android emulator and iOS simulator
  plumbing proof. Build/emulator/simulator evidence only.
- [ ] Release candidate cut from a named commit with CI green on
  that exact head (all check-runs success, tally recorded).
- [ ] Version/build numbers bumped consistently on every
  platform; changelog written from merged PRs, not memory.
- [ ] Desktop FFmpeg bundled into the macOS/Windows/Linux apps
  (today: system PATH / `TONGCUT_FFMPEG`; Android and iOS bundle
  LGPL FFmpeg already) and proven on a clean machine with no
  system FFmpeg: import → preview → export.
- [ ] Shipping FFmpeg/deps source-built at the `DEPS_PIN.txt`
  pins (17 deps, version + URL + SHA-256, zero TODO) on every
  platform, licence gate green on the shipped binaries; codec
  patent licensing reviewed by owner/counsel.

## Signing (none done yet)

- [ ] Android: upload keystore created and backed up outside the
  repo, Play App Signing enrolled, signed AAB built and verified.
- [ ] iOS: Apple distribution certificate + provisioning profile,
  App Store Connect app record created, signed archive built.
- [ ] macOS: Developer ID signing + notarization + stapling,
  DMG installs and launches on a clean Mac.
- [ ] Windows: code-signing certificate (or Microsoft Store
  account — not yet confirmed) and signed installer (Inno Setup
  script exists; unsigned today).
- [ ] Linux: package channel decided (Flatpak manifest,
  .desktop/metainfo exist; Flathub account not yet confirmed)
  and signed/published artefact verified.

## Real-device gate (all NOT RUN today)

- [ ] Every device class in docs/DEVICE_MATRIX.md flipped from
  NOT RUN only by a dated smoke record (device, OS, build,
  tester, per-line pass/fail) via docs/DEVICE_SMOKE.md:
  low-end Android, mid/flagship Android, Android tablet/
  foldable, iPhone, iPad, Windows, Mac Apple Silicon, Mac
  Intel, Linux desktop.
- [ ] Per device: offline install/launch, import own
  video/photo/audio, trim/split/reorder, filter + text +
  beauty preview, 1080p export played in the platform player
  with audio sync checked, kill/relaunch draft recovery.
- [ ] Mobile specifics on hardware: picker by hand, gallery/
  Photos publish, drafts in app-support storage survive
  relaunch, photo export lands in the gallery/Photos.
- [ ] Hardware encoders proven by trial encode on real GPUs
  (MediaCodec, VideoToolbox incl. HEVC end-to-end, MF/NVENC/
  QSV/AMF, VAAPI) — listing an encoder is not proof.
- [ ] Performance gates measured per device class: preview fps,
  1080p/4K export time, peak memory, thermal on a 5+ minute
  1080p project, low-end proxy smoothness.
- [ ] Beauty on a real face (only after the landmark-model
  bundling decision in docs/BEAUTY_MODEL_LICENCES.md): model
  bundled with hash + notices, applied in preview and export,
  before/after and fps recorded. Until then beauty must not be
  advertised as applied to user footage.

## Accessibility and localisation

- [ ] Screen-reader traversal recorded on devices (TalkBack,
  VoiceOver, Narrator, Orca): home + editor reachable controls
  announced — checklist exists, traversal NOT RUN.
- [ ] Large-text and touch-target behaviour checked on phone,
  tablet and desktop sizes.
- [ ] EN/PA/HI localisation wired into the UI (`tongcut_l10n`
  is model-only today) and native-speaker reviewed before any
  language is advertised.

## Store, privacy and legal

- [ ] Store listings finalised from the drafts (Play, App Store,
  Microsoft, Linux): real screenshots per required size from
  the actual app (headless design renders are not store
  screenshots), descriptions matching docs/FEATURE_MATRIX.md —
  no feature claimed beyond its wired/model-only/NOT RUN state.
- [ ] Privacy policy published at a stable public URL; support
  email/website live.
- [ ] Data-safety (Play) and privacy-label (App Store) forms
  finalised against the real signed build, incl. bundled
  privacy manifests and every third-party SDK/model actually
  shipped.
- [ ] Age ratings completed per store.
- [ ] Pricing / in-app-purchase decision made by the owner and
  reflected identically in every listing.
- [x] Starter asset pack licence manifest complete (64 own
  assets, SHA-256, MIT, no UNKNOWN) and OFL font licences
  bundled in-app; no CapCut code or assets in the product.
- [ ] Licence audit repeated on the exact release artefact for
  anything beyond the starter pack/fonts (models, music, LUTs,
  stickers) before submission.

## Beta and release decision

- [ ] Beta distributed through store channels (Play internal
  track, TestFlight, and desktop equivalents) and installed
  from those channels on real devices; beta matrix in
  docs/BETA.md filled with dated records (13 classes, all
  NOT RUN today).
- [ ] Crash/issue triage from beta closed or explicitly waived
  by the owner with the waiver recorded.
- [ ] Rollback plan per platform (previous signed artefact kept,
  store halt/rollback steps written down).
- [ ] Owner go/no-go recorded against this checklist with every
  remaining unchecked box named; no "ready" claim while device,
  signing or store boxes above are unchecked.
