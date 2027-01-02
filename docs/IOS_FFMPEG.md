# TongCut iOS bundled FFmpeg + Photos picker (K1)

Status: implemented in K1. Proof is the `ios-ffmpeg` CI workflow
(macOS runner): device-arm64 packaging + simulator execution.
**Real iPhone/iPad run: NOT RUN** (docs/DEVICE_MATRIX.md). No
signing secrets, no submission: the device build in CI is
unsigned (`--no-codesign`); signing/distribution stays with the
owner's Apple Developer account and Mac.

## Why in-process

Android (J2) ships FFmpeg as executables in jniLibs. iOS cannot
spawn a bundled executable — there is no process execution from
the app bundle, and App Store rules forbid downloading/executing
code. So on iOS the pinned LGPL FFmpeg runs **in-process**:

- The LGPL shared libraries are dynamic frameworks
  (`libavcodec.framework`, `libavformat`, `libavfilter`,
  `libavdevice`, `libavutil`, `libswscale`, `libswresample`),
  assembled per slice into XCFrameworks. Dynamic frameworks keep
  the LGPL relink/replace obligation honourable.
- The FFmpeg/ffprobe command-line front-ends (fftools objects
  from the `--with-programs` build) are linked into
  `TongCutFFmpeg.framework` with `main` renamed to
  `tongcut_ffmpeg_main` / `tongcut_ffprobe_main`.
  `TongCutFFmpegRunner.swift` dlopens it (no link-time dependency,
  so UI-only builds still link), serialises runs on one queue
  (the front-ends keep global state and are not re-entrant),
  captures stdout/stderr through pipes, forwards `-progress`
  updates, and cancels via SIGINT, which FFmpeg's own handler
  turns into a clean stop. The staged build resets FFmpeg's
  signal counter at the start of each run so a cancel cannot
  poison the next export; that patch and the ffprobe
  `program_name` rename are applied by `stage-ios.sh` to the
  recompiled front-end files only — upstream sources are never
  modified in the repo.
- Encoding is VideoToolbox hardware: `h264_videotoolbox` for
  H.264 export/sample clips, `hevc_videotoolbox` compiled in and
  recognised by the capability probe. The bundled LGPL build has
  no libopenh264/libx264; the gateway override
  (`IosMediaGateway.exportVideoEncoder`) is what makes export
  possible, exactly like `h264_mediacodec` on Android.

## Build + staging

```sh
native/ffmpeg/scripts/fetch-verify.sh          # PGP + SHA-256 pin
TC_IOS_SLICES="device-arm64 sim-arm64" \
  native/ffmpeg/scripts/build-ios.sh --with-programs
native/ffmpeg/scripts/stage-ios.sh device-arm64 sim-arm64
```

`build-ios.sh` (I3 recipe): FFmpeg 9.1 pinned, `--disable-gpl
--disable-nonfree --disable-version3`, explicit component
allowlists (common.sh), VideoToolbox/AudioToolbox, system zlib,
minimum iOS 16.0 (the Xcode project's deployment target is 16.0
to match). `stage-ios.sh` fails closed on missing
prefixes/objects, wrong architecture, GPL references, missing
exported symbols, or missing VideoToolbox encoders, and writes:

- `apps/tongcut/ios/Frameworks/*.xcframework` (git-ignored
  artefacts, never committed; device-arm64 + sim-arm64 slices,
  sim-x86_64 supported by the scripts),
- `apps/tongcut/ios/Frameworks/ffmpeg-licence/` (licence notices,
  per-slice build info, staging record),
- a `.tongcut-require-bundled` marker: once staged, the Xcode
  embed phase must embed completely or fail the build.

The Runner target's "Embed Bundled FFmpeg (K1)" script phase
(`embed-ios-frameworks.sh`) copies the slice matching
`PLATFORM_NAME`/`ARCHS` into the app bundle, codesigns embedded
frameworks with the build's identity (ad-hoc when unsigned), and
embeds `ffmpeg-licence/`. Without staging it warns and builds
UI-only — media calls then fail honestly at runtime
(`frameworkMissing`), mirroring the Android jniLibs rule. Script
phase instead of pbxproj file references is deliberate: the
XCFrameworks do not exist in a fresh checkout.

Each framework carries `Info.plist` + `PrivacyInfo.xcprivacy`;
the app carries its own privacy manifest (no tracking, no data
collection) and `NSPhotoLibraryAddUsageDescription` /
`NSPhotoLibraryUsageDescription` strings.

## Text burn-in + complex-graph hang hardening (slice E)

This build has no `drawtext`/`subtitles`/`ass` filter (no
external deps), so text/caption/word-sticker clips burn in as
pre-rendered transparent overlay PNGs painted in-app with the
bundled OFL fonts (planner `TextBurnInMode.prerenderedOverlay`,
`text_overlay_raster.dart`) — no libass build needed, and Indic
shaping comes from Flutter's text engine. Complex timelines are
hang-hardened: tpad-ed overlay secondaries, bounded loop
inputs, thread caps, stall watchdog with cancel-once, bounded
capture. Design + proof scope: docs/SLICE_E_IOS_TEXT_HANG.md.
Simulator XCTest/binary-e2e proof is wired in CI; real device
remains NOT RUN.

Slice K2 (PR #163 simulator gate hung at exporting,
overall=0.0, until the 240s e2e bound): the stall watchdog
reset on any `-progress` callback, so non-advancing out_time
masked a wedged encode, and exports queued FIFO behind
background gateway runs (waveform decode, preview stills) on
the serial in-process queue. Fixes: watchdog resets only on
advancing out_time; exports jump queued background runs
(zero-duration waveform decode stays background; a wedged
gateway fails queued tasks fast); `-allow_sw 1` permits
VideoToolbox software-encoder fallback where no hardware
session exists (simulator — hardware still preferred on
device); shape/image loop inputs are CFR at project fps like
text/canvas inputs; preview decoder texture is released
before encoding. XCTest
`testPlannerShaped720pComplexGraphCompletes` pins the exact
planner 720p shape below the app binary. NOT RUN on a
simulator until ios-ffmpeg CI is green on that head.

## Picker import + Photos export

Dart: `IosNativeBridge` / `IosMediaGateway`
(`apps/tongcut/lib/editor/ios_media.dart`), same
`au.parmtech.tongcut/native_media` channel name as Android, wired
into `EditorController` via the shared `NativeMediaBridge`
abstraction. Swift: `IosMediaBridge.swift`.

- **Gallery import**: `PHPickerViewController` (videos + images,
  multi-select, current representation). PHPicker runs
  out-of-process, so **no Photos read permission is requested**.
  Picked files are copied into app-private `Documents/imports/`
  (unique names, extension preserved) and go through the same
  ffprobe/validate/import path as every other import. Cancel is
  an empty list, not an error.
- **Files import**: `UIDocumentPickerViewController` (movie /
  video / image / audio, multi-select, as-copy), copied into the
  same imports folder.
- **Export save**: encode to app-private `Documents/exports/`,
  promote temp → final only on success, then
  `PHPhotoLibrary` add-only authorization +
  `PHAssetCreationRequest` video save; the Photos local
  identifier is reported in the status line. A partial export
  never reaches Photos, and a denied permission keeps the file
  in the exports folder with an honest status message.

## Proof (exact scope)

`ios-ffmpeg` CI (macos-latest, arm64):

1. Fetch + PGP/SHA-256 verify pinned FFmpeg 9.1; build
   device-arm64 and sim-arm64 LGPL FFmpeg with programs;
   `check-no-gpl.sh` on both; VideoToolbox encoder config
   asserted.
2. Stage frameworks/XCFrameworks; per-framework `lipo -info`
   for both slices; `otool -L` recorded.
3. `flutter build ios --release --no-codesign` (device) and
   verify the `.app`: all 8 frameworks present, arm64, privacy
   manifests, licence notices, Photos usage string. Packaging
   evidence only — unsigned, not installed on a device.
4. `flutter build ios --simulator --debug`, then
   `xcodebuild test` RunnerTests on an iPhone simulator with
   `TONGCUT_REQUIRE_BUNDLED_FFMPEG=1` and photos-add pre-granted
   (`simctl privacy`): encoders contain VideoToolbox and no GPL
   names; synthetic clip generated with `h264_videotoolbox`,
   probed by in-process ffprobe (h264 + aac), preview frame
   extracted as PNG, export transcode with progress, second
   in-process run after export, and the export saved to Photos
   through the bridge's own code path. Import-destination naming
   unit-tested.
5. Dart tests (`test/ios_media_test.dart`) pin the channel
   contract, VideoToolbox gateway selection, honest failure, and
   picker→import→export→publish through the controller with
   fakes.

Release staging (packaging slice): the `release-builds.yml` iOS
job runs this same recipe (fetch-verify, device-arm64 + sim-arm64
build, licence gate, `stage-ios.sh`) before `flutter build ipa`,
with `TONGCUT_REQUIRE_BUNDLED_FFMPEG=1` so the embed phase fails
closed without frameworks, and verifies all 8 frameworks +
privacy manifests + licence notices inside the IPA before upload.
The workflow is dispatch-only, signing secrets are owner-set, and
it has NOT RUN as a signed release build yet.

NOT RUN / not claimed: real iPhone or iPad (install, launch,
picker UI by hand, VideoToolbox encode on device silicon,
thermal/performance), PHPicker/Files UI automation, signed
build, TestFlight/App Store submission, HEVC export end-to-end
(encoder compiled in + probe-recognised only), iPad layout proof.
Fill docs/DEVICE_MATRIX.md only from a recorded device run.

## Owner Mac checklist (when ready)

1. `fetch-verify.sh`, build + stage as above (device-arm64 is
   enough for a phone build).
2. Open `apps/tongcut/ios/Runner.xcworkspace`, select your team
   for signing (no secrets in repo), run on your iPhone.
3. Import from Photos, trim, export; confirm the video appears
   in Photos and record the run in docs/DEVICE_MATRIX.md.
