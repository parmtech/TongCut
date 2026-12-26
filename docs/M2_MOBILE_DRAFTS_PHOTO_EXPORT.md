# M2 — Mobile drafts directory + photo export

Worker M2, branch `feat/m2-mobile-drafts-photo-export`, base main
`869f6f71`. Own code/assets only; AI skipped. This slice closes
the two honest limits L2 recorded: mobile drafts fell back to a
temp path, and photo export/render was not wired.

## Mobile drafts directory (app-support, no temp fallback)

- The existing `au.parmtech.tongcut/native_media` platform channel
  now reports `appSupportDir` + `draftsDir` in `nativePaths`, and
  the Dart bridge (`NativeMediaBridge`) exposes
  `appSupportDir()` / `draftsDir()`:
  - **Android**: `appSupportDir` is `filesDir` (persistent
    internal app storage — Android's app-support equivalent,
    never cache/temp); `draftsDir` is `filesDir/drafts`, created
    by `AndroidMediaBridge`. Dart derives the same paths from
    `filesDir` if an older native side omits them (exact, not a
    purgeable fallback).
  - **iOS**: `appSupportDir` is `Library/Application Support`,
    `draftsDir` is `appSupportDir/drafts`, created by
    `IosMediaBridge`. Dart requires both keys and fails closed
    if they are missing — drafts are never derived from
    Documents, Caches or tmp.
- `resolveDraftsDirectory` / `openDefaultDraftStore`
  (`lib/home/drafts_directory.dart`): mobile resolution goes
  through the channel and validates the returned path (non-empty,
  absolute). Channel missing/error/bad path throws
  `DraftsDirectoryException` — **there is no temp fallback on
  mobile**. `$TONGCUT_DRAFTS_DIR` remains an explicit override on
  every platform (tests/dev; never set implicitly). Desktop keeps
  `$HOME/.tongcut/drafts` (temp only when no home exists).
- `DraftStore.defaultRoot()` (synchronous) now throws on
  Android/iOS without the override instead of returning the temp
  path, so no caller can silently regress to temp drafts.
- Home and Photo screens resolve the store asynchronously at
  startup: loading state, then drafts; on failure an honest
  error with Retry (home) / disabled save+export with the reason
  (photo). Injected stores (tests, home → photo) stay synchronous.

## Photo export wired

- `lib/photo/photo_exporter.dart` renders a `PhotoEditSession`
  with `dart:ui` to a real PNG: crop, quarter-turn rotation,
  horizontal flip (flip-then-rotate, same composition as the
  preview), the chosen K4 filter preset through the **same
  colour matrix as the preview** (`photoFilterColorMatrix`,
  shared so preview = export for colour), and text overlays at
  their recorded bounds (preview text now also sits at recorded
  bounds).
- Output is written to a temp file in the output directory and
  renamed into place only when complete; existing files are
  de-duplicated (`-2`, `-3`), never overwritten. Long edge is
  capped at 4096px with a warning (mobile canvas memory). PNG is
  lossless; `dart:ui` has no JPEG encoder.
- Flow (`exportPhotoSession` + Photo screen **Export photo**
  button): render into the app exports directory on mobile, then
  publish the finished file to the gallery — Android MediaStore
  **Images under Pictures/TongCut** (`publishPhoto`; app-specific
  Pictures before API 29), iOS Photos as an **image asset**
  (`creationRequestForAssetFromImage`, add-only permission).
  Desktop writes to `<drafts>/exports` and shows the path.
  Gallery publish failure keeps the rendered file and says so;
  publishing only ever happens after the render is complete.
  Non-image names are refused natively instead of guessed.
- Honest limits, surfaced as export warnings in the UI (never
  silently dropped): beauty strengths recorded but not rendered
  (no landmark model chosen), sticker artwork not drawn (ids
  recorded), filter gamma/hue not modelled in preview or export,
  animated sources export the first frame. A chosen filter whose
  preset is unavailable, a source whose pixel size no longer
  matches the session, and unreadable sources all fail closed.

## Proven (local Linux, Flutter from `~/workspace/tools/flutter`)

- `flutter analyze --no-fatal-infos`: **no issues**.
- `flutter test` (full app suite, real-FFmpeg tests against the
  locally built pinned LGPL FFmpeg prefix): **124 pass / 0 fail /
  0 skip** (106 baseline + 18 new M2 tests in
  `test/mobile_drafts_photo_export_test.dart`: mobile root rules
  incl. temp-fallback refusal, channel resolution success/failure/
  bad-path, app-support draft save/load, home error+retry widget,
  photo render crop/flip/rotate pixel checks, filter matrix,
  beauty/sticker/gamma warnings, text drawn, fail-closed cases,
  scale cap + de-duplication, desktop file flow, mobile gallery
  publish + publish-failure-keeps-file, photo-screen export
  button writing a real PNG). Touched suites also run singly:
  android_media 5/5, ios_media 6/6, draft_store 11/11,
  home_templates_photo 11/11 (channel contracts now pin
  appSupportDir/draftsDir/publishPhoto).
- Kotlin JVM tests (`AndroidMediaFilesTest`, +1 photo-publish
  test), Android instrumented tests (+3: draftsDir app-support,
  photo publish/copy-back, non-image refusal) and iOS XCTest
  (+4: Application Support drafts, isImagePath, Photos image
  save, non-image refusal) are added for CI — **not run locally**
  (no Android SDK/Xcode on this host); CI emulator/simulator
  results are the evidence when they run, and are still not
  real-device evidence.

## NOT RUN

Real-device draft persistence/recovery and photo export/gallery
publish on Android/iOS (**NOT RUN** — no physical device run;
emulator/simulator instrumented + XCTest cases for draftsDir and
photo publish are added for CI and are emulator/simulator
evidence only when CI runs them), beauty rendering, sticker
artwork rendering, filter gamma/hue modelling, JPEG export,
screen-reader traversal of the new states, signed builds.
