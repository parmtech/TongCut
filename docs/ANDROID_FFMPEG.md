# TongCut Android — bundled FFmpeg, picker import, gallery export (J2)

Status: implemented in code + CI. Real-device run: **NOT RUN** yet
(see `docs/DEVICE_MATRIX.md`). Emulator proof runs in the
`android-ffmpeg` workflow (x86_64); the shipped build is arm64-v8a.

## What ships in the APK/AAB

The pinned LGPL FFmpeg (`native/ffmpeg/VERSION_PIN.txt`, currently
9.1, `--disable-gpl --disable-nonfree --disable-version3`) is built
in CI for arm64-v8a with MediaCodec hardware encoders
(`h264_mediacodec`, `hevc_mediacodec`, `vp9_mediacodec`,
`av1_mediacodec`) and no external deps yet (native codecs only —
H.264/H.265 software encode would need libopenh264/kvazaar
cross-builds, still TODO in `DEPS_PIN.txt`).

Staged into `apps/tongcut/android/app/src/main/jniLibs/arm64-v8a/`
by `native/ffmpeg/scripts/stage-android.sh` (CI-built artefacts,
git-ignored, never committed):

| File | What it is |
|---|---|
| `libffmpeg.so`, `libffprobe.so` | The FFmpeg/ffprobe **executables**, renamed so Android extracts them to the native library directory, the only place app code may execute from |
| `libavcodec.so`, `libavformat.so`, `libavfilter.so`, `libavdevice.so`, `libavutil.so`, `libswscale.so`, `libswresample.so` | LGPL shared libraries, unversioned names + rewritten SONAME/DT_NEEDED (Android only packages plain `lib*.so`) |

Packaging rules in `android/app/build.gradle.kts`:
`abiFilters = arm64-v8a` by default (`TONGCUT_ABIS` overrides, the
emulator job uses `x86_64`), `jniLibs.useLegacyPackaging = true`,
and `android:extractNativeLibs="true"` in the manifest so the
executables exist as real files at runtime. Release builds **fail
closed** when the staged libraries are missing
(`TONGCUT_ALLOW_MISSING_FFMPEG=true` is the explicit UI-only
override); debug builds warn.

Licence notices and the exact build record ship inside the app at
`assets/ffmpeg/` (`LICENCE_NOTICES.md`, `BUILD_INFO.txt`,
`SHA256SUMS-<abi>.txt`), copied by the staging script. Libraries
stay shared/replaceable for LGPL relink compliance.

## How the app uses it

- `lib/editor/android_media.dart` — `AndroidMediaGateway` resolves
  the native library directory over the
  `au.parmtech.tongcut/native_media` method channel and runs
  `$nativeLibraryDir/libffmpeg.so` / `libffprobe.so` with
  `LD_LIBRARY_PATH=$nativeLibraryDir`. There is no fallback to a
  PATH ffmpeg (Android has none; provenance stays clean). Export
  selects `h264_mediacodec` (`MediaGateway.exportVideoEncoder`),
  and the encoder probe recognises MediaCodec encoders for the
  capability check.
- Import: editor Import dialog → **Gallery** (system photo picker
  API 33+, document picker before) or **Files** (document picker,
  video/image/audio, multi-select up to 20). Picked content is
  copied into app-private `files/imports/` by
  `AndroidMediaBridge.copyUriToImports`, then probed/validated/
  imported through the same path as a typed desktop path. No
  storage permission is requested on any API level.
- Export: editor Export dialog on Android has no path field
  (scoped storage). The encode writes to app-private
  `files/exports/` (temp → final promotion only on success, as on
  desktop), then the finished file is published to
  **Movies/TongCut** in the public gallery via MediaStore
  (`IS_PENDING` until the copy completes, so no partial file ever
  appears). API < 29 uses the app-specific Movies folder +
  media scan. Still no permission.
- Sample clip generation uses `h264_mediacodec` on Android (the
  bundled build has no GPL libx264; desktop sample generation is
  unchanged).

## CI proof (`android-ffmpeg.yml`)

1. **arm64-apk**: fetch+verify pinned source → build arm64-v8a
   `--with-programs` → `check-no-gpl.sh` → stage → Kotlin unit
   tests → release APK (debug-signed fallback; not a store build)
   → verify APK contains the 8 `.so` files + licence assets and no
   non-arm64 native libs → upload APK + staged libs as artefacts.
2. **emulator-x86_64**: same build for x86_64 (emulator ABI only,
   not shipped) → debug APK → API 34 emulator:
   `emulator-smoke.sh` (install, launch, extracted libs, bundled
   ffmpeg version/buildconf/encoders, synthetic clip, filtered
   MediaCodec export, ffprobe verify) + instrumented tests
   (`AndroidMediaBridgeTest`: bundled execution, synthetic export,
   MediaStore publish + copy-back round-trip).

## Honest limits / NOT RUN

- **Real Android device: NOT RUN.** No physical Pixel/Samsung/
  low-end run yet; MediaCodec encoder behaviour, photo-picker UX
  and gallery visibility must be recorded per
  `docs/DEVICE_MATRIX.md` before any device claim.
- Picker UI itself is not automated in CI (the copy/publish logic
  behind it is instrumented-tested; the intent launch is not).
- arm64-v8a only: 32-bit ARM and x86_64 devices are not served by
  the shipped build (x86_64 exists only for emulator proof).
- No libopenh264/kvazaar/vpx/svtav1/opus/lame/ass/webp in the
  Android build yet: VP9/AV1/HEVC export depends on device
  MediaCodec support, MP3 encode and subtitle burn-in are absent
  on Android until the deps cross-build lands.
- Background export, share sheet, and hardware-encoder max-size
  probing are still future work; capability stays probe-based.
