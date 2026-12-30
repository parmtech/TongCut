# Desktop bundled FFmpeg (N2)

TongCut's desktop builds (Linux, Windows, macOS) ship the pinned
LGPL FFmpeg inside the app bundle. A shipped desktop build needs
no system FFmpeg on PATH and none of the codec libraries
installed. This is the desktop counterpart of
`docs/ANDROID_FFMPEG.md` (J2/K2) and `docs/IOS_FFMPEG.md` (K1);
the same pinned source (`native/ffmpeg/VERSION_PIN.txt`, FFmpeg
9.1, `--disable-gpl --disable-nonfree --disable-version3`) and the
same licence gate (`scripts/check-no-gpl.sh`) apply. No GPL or
nonfree component is bundled on any desktop platform.

## Bundle layout and resolution

Staging (`native/ffmpeg/scripts/stage-desktop.sh <platform>`)
copies the CI-built prefix into a git-ignored
`apps/tongcut/<platform>/ffmpeg-bundle/` artefact (never
committed), and the platform build installs it as `ffmpeg/`:

| Platform | In-app location | Libraries |
|---|---|---|
| Linux | `<bundle>/ffmpeg/` beside `tongcut` | `ffmpeg/lib/*.so.*`, rpath `$ORIGIN`/`$ORIGIN/lib` |
| Windows | `<install>/ffmpeg/` beside `tongcut.exe` | DLLs beside `ffmpeg.exe` (Windows loader search) |
| macOS | `tongcut.app/Contents/Resources/ffmpeg/` | `ffmpeg/lib/*.dylib`, `@rpath` + `@loader_path` |

`LICENCE_NOTICES.md`, `tongcut-ffmpeg-build-info.txt` and
`BUNDLED_FFMPEG.txt` (version + per-file SHA-256 manifest) ship
beside the binaries. External dependency libraries are bundled
transitively (DT_NEEDED / DLL / otool closure), except OS and
driver libraries that must come from the host (libc/libstdc++/
GL on Linux — libva/libdrm *are* bundled because FFmpeg links
them and must start without a VAAPI stack; System32 DLLs on
Windows; `/usr/lib` + `/System` on macOS).

The app resolver (`resolveDesktopFfmpeg` in
`apps/tongcut/lib/editor/media_gateway.dart`) picks, in order:
explicit arguments (Android delegate), then the bundled pair
relative to the running executable, then
`TONGCUT_FFMPEG`/`TONGCUT_FFPROBE` (development/CI), then PATH
(development fallback only). A partial bundle is used as-is so it
fails honestly instead of silently switching FFmpeg builds.

## Build, stage, prove (what CI does)

`flutter-ci.yml` desktop jobs (`build-linux`, `build-windows`,
`build-macos-ios`) each: build the pinned LGPL FFmpeg with
programs, run the licence gate, stage the bundle, build the app
with `TONGCUT_REQUIRE_BUNDLED_FFMPEG=true` (the Linux/Windows
CMake install rules and the macOS Runner "Bundle FFmpeg" build
phase fail closed if staging was skipped; without the variable a
UI-only dev build warns), then run
`native/ffmpeg/scripts/verify-desktop-bundle.sh` against the
`ffmpeg/` directory **inside the built app bundle**: clean
environment (no PATH/`LD_LIBRARY_PATH` help), version, licence
gate, synthetic encode, ffprobe verification of codec/size/
duration.

- Linux: pinned external deps built from `DEPS_PIN.txt`
  (`build-deps-linux.sh`, slice 15; no distro codec `-dev`
  packages — libva/libdrm headers are the documented VAAPI
  driver-interface exception), required encoder `libopenh264`.
  See `docs/PACKAGING_CI_DEPTH.md`.
- Windows: MSYS2 UCRT64 packages plus kvazaar/nv-codec-headers/
  libvpl built from `DEPS_PIN.txt` (`build-deps-pinned.sh`),
  MediaFoundation + NVENC/QSV/AMF compiled in, required encoder
  `libopenh264`.
- macOS: pinned external deps built from `DEPS_PIN.txt`
  (`build-deps-macos.sh`, SHA-256 verified, no Homebrew codec
  libraries: freetype/fribidi/harfbuzz/libass, lame, opus,
  libopenh264, kvazaar, libvpx, SVT-AV1, dav1d, webp; system
  zlib) plus VideoToolbox (`build-macos.sh` with
  `TC_DEPS_PREFIX` set defaults to that full set). Required
  encoders verified in-bundle: `libopenh264` (software) and
  `h264_videotoolbox` (hardware). Universal arm64+x86_64
  (slice 15): deps + FFmpeg are built for both archs
  (cross-compiling the non-host arch), lipo-merged fail-closed
  (`make-universal-macos.sh`), and every Mach-O in the `.app`
  is arch-asserted (`verify-universal-macos.sh`). Only the
  host-arch slice executes in CI; the other slice is
  compile/link/arch proof, NOT RUN on that hardware. Without a deps prefix
  `build-macos.sh` still produces the native + VideoToolbox-only
  proof build (ffmpeg-ci); that reduced bundle must not ship as
  a release. Staged binaries are ad-hoc signed so they execute;
  that is not Developer ID signing or notarization.

## Honest limits / NOT RUN

- **Windows hardware encode (MediaFoundation, NVENC, QSV, AMF):
  NOT PROVEN.** The encoders are compiled in and
  `probe-encoders.sh windows` trial results are recorded in CI,
  but GitHub runners have no GPU; a trial pass on a real Windows
  GPU host is still required. Same for Linux VAAPI/NVENC/QSV.
  The macOS VideoToolbox encode is proven on the CI runner only,
  not on a real Mac.
- **No real desktop device run** (clean-machine install,
  import→preview→export in the GUI) on Linux, Windows or macOS.
  CI proves the bundled binaries inside the built bundle encode
  and probe; it does not prove the GUI spawning them on a user
  machine. On macOS the app is sandboxed; spawning the bundled
  helper from the signed/sandboxed app is NOT RUN.
- **Release staging is wired, signing is not**: the manual
  `release-builds.yml` desktop jobs (macOS/Windows/Linux, N5a)
  now build + stage the pinned LGPL FFmpeg with the same recipe
  as `flutter-ci.yml`, build with
  `TONGCUT_REQUIRE_BUNDLED_FFMPEG=true` (fail closed if staging
  was skipped) and run `verify-desktop-bundle.sh` on the
  in-bundle binaries before packaging; `release/
  validate_release_configs.py` statically gates those steps in
  PR CI. The workflow is dispatch-only and has **NOT RUN** as a
  release build yet. Artefacts stay labelled UNSIGNED: nested
  signing (Authenticode incl. bundled DLLs / Developer ID +
  notarization) and any store submission remain owner-gated.
  Do not ship a desktop release built without the staged bundle.
- Linux dependency libraries are built from the pinned
  `DEPS_PIN.txt` sources in CI (slice 15); libva/libdrm remain
  host driver-interface libraries (bundled closure, driver from
  the user's system). Windows MSYS2 codec packages remain the
  recorded-version exception in `DEPS_PIN.txt`.
