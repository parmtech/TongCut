# TongCut — FFmpeg LGPL build plan (S3 prep, local only)

Status (J3, 2026-12-26): **Linux LGPL build proven; Android/macOS/iOS
builds in CI; Windows real MSYS2 UCRT64 build in CI (software encoders
trial-proven, MF/NVENC/QSV/AMF compiled in, HW trial NOT PROVEN on
GPU-less runner); all external deps pinned in DEPS_PIN.txt; kvazaar
H.265 software fallback on by default; no device proof yet.** See ENCODER_MATRIX.md for proven vs NOT RUN per platform.
Nothing here is shipped; release still needs device matrix + counsel.

## 1. Pin
- FFmpeg **9.1 "Gauss"** (2026-11-20). `VERSION_PIN.txt` now records the
  SHA-256 and signing-key fingerprint from the I3 PGP-verified fetch;
  `scripts/fetch-verify.sh` verifies both, fail-closed. External deps:
  `DEPS_PIN.txt` (all rows pinned with SHA-256 since J3).
- Local system ffmpeg is also 9.1 (libavcodec 63.24.100, libavfilter 12.8.100)
  but is an Ubuntu **GPL** build — smoke results do not validate this LGPL config.

## 2. Licence posture (core decision)
- Configure: `--disable-gpl --disable-nonfree --disable-version3` → FFmpeg
  remains **LGPL-2.1-or-later**. Shared libraries / dynamic frameworks on every
  platform so users can relink/replace FFmpeg (LGPL obligation); embed
  `LICENCE_NOTICES.template.md` filled in + offer corresponding source.
- **Excluded GPL / nonfree / version3 components** (never enable; `check-no-gpl.sh` gates CI):
  `libx264`, `libx265`, `libxvid`, `libvidstab`, `librubberband`, `frei0r`,
  `libdvdread`, `libdvdnav`, `libcdio` (GPL), `libfdk-aac` (nonfree),
  OpenSSL with FFmpeg (nonfree), `libopencore-amrwb`/`libvo-amrwbenc` (version3),
  `libgnutls` if it forces version3 in the pinned build (we disable network anyway).
- Consequence: **no software x264/x265**. H.264/HEVC encode = hardware first
  (see `ENCODER_PROBE.md`), software fallback `libopenh264` (BSD-2, Cisco;
  limited profiles/quality, H.264 patent-pool note for counsel) and optionally
  `libkvazaar` (BSD-3 HEVC; evaluate quality/speed in CI before enabling).
  VP9 (`libvpx`, BSD), AV1 encode (`libaom`/`libsvtav1`, BSD — optional, slow),
  Opus (BSD), MP3 (`libmp3lame`, LGPL), native AAC encoder (LGPL) cover the rest.
  Patent licensing for H.264/HEVC/AAC is separate from copyright licence — owner/counsel item, not solved here.
- Allowed external libs (each pinned+checksummed, notices shipped): libopus,
  libmp3lame, libvpx, libopenh264, libass (ISC), freetype, fribidi (LGPL),
  harfbuzz (MIT), libwebp (BSD), zlib; platform HW header libs nv-codec-headers
  (MIT), libvpl (MIT), AMF headers (MIT), VAAPI/libdrm (MIT/X11).
- `--disable-everything` + curated enable lists in `scripts/common.sh`
  (demux/mux/parse/bsf/decode/encode/filter whitelist, file/pipe protocols only,
  `--disable-network --disable-avdevice --disable-programs`: TongCut links
  libavcodec/libavformat/libavfilter/libswscale/libswresample/libavutil, it does
  not exec an `ffmpeg` binary — required on iOS/Android store rules anyway).

## 3. Per-platform (scripts in `scripts/`, implemented I3; `--dry-run` prints configure)
| Platform | Toolchain (CI-pinned) | Arch | HW encode | Packaging |
|---|---|---|---|---|
| Android | NDK r27+ clang, API 26+ | arm64-v8a, armeabi-v7a, x86_64 | MediaCodec `h264/hevc_mediacodec` | `.so` in AAB, 16 KB page align |
| iOS | Xcode clang, min iOS 16 | arm64 + sim | VideoToolbox `h264/hevc_videotoolbox` | dynamic XCFramework |
| macOS | Xcode clang, min 13 | arm64+x86_64 universal | VideoToolbox | dylibs in .app, sign+notarize |
| Windows | MSYS2 UCRT64 GCC (J3 proven path; MSVC/vcpkg kept as script option, NOT RUN), MSYS2 deps + pinned-source kvazaar/nv-codec-headers/libvpl | x64 (+arm64 later) | MediaFoundation `h264/hevc_mf`, NVENC, QSV, AMF | DLLs beside exe, Authenticode |
| Linux | gcc/clang, pinned glibc baseline container | x86_64, aarch64 | VAAPI, NVENC, QSV | AppImage/Flatpak/deb shared libs |

Deps are cross-built per platform/ABI into a prefix first (same pins), then
FFmpeg configure with `COMMON_FLAGS` + platform flags. Reproducibility: record
configure line, compiler version, dep pins in build artifact; strip binaries,
archive symbols separately.

## 4. Encoder probe — see `ENCODER_PROBE.md`
## 5. Preview/export parity — see `FILTERGRAPH_PARITY.md`

## 6. Local smoke (actually run, 2026-12-25, this machine)
System: Linux x86_64, `/usr/bin/ffmpeg` 9.1, gcc 13 Ubuntu,
`--enable-gpl … --enable-libx264 --enable-libx265 … --enable-shared`
(full `-buildconf` in `smoke/SMOKE_LOG.txt`).
Command (crop+eq filter, testsrc2+sine → MP4) and probe: `smoke/run-smoke.sh`,
full log `smoke/SMOKE_LOG.txt`, output `smoke/smoke.mp4`
(765,060 bytes, sha256 `c65a7b6872d71ccdb019b113e7843952071def697658de92629cd3cfea098ded`).
Result: exit 0; ffprobe: h264 High 960×540 yuv420p 30 fps 60 frames 2.000 s
~2919 kb/s + AAC-LC 44.1 kHz mono; duration 2.000 s, 3060 kb/s.
Caveat repeated: encoder was libx264 (GPL system build) — validates
filtergraph/mux/probe only, **not** LGPL encoder availability or quality.

## 7. CI (`.github/workflows/ffmpeg-ci.yml`, I3) and what remains
Done in CI: script dry-runs all platforms, GPL-dep refusal, licence-gate
fixtures, Dart analyze/tests, Linux LGPL build + probe + synthetic export
integration (H.264/VP9/AV1 required), Android arm64 build, macOS arm64 +
iOS device-arm64 builds with VideoToolbox trial probe, Windows real UCRT64 build + software-encoder probe (J3).
Still remaining before release:
1. Cross-build deps per platform/ABI at the `DEPS_PIN.txt` pins for
   shipping (CI distro/MSYS2 packages are recorded bootstrap versions
   and may differ from pins; Android deps cross-built from pins since
   K2, macOS deps built from pins since the packaging slice
   (`build-deps-macos.sh`, host arch only — universal bundle still
   open); iOS still native+VideoToolbox only). Pins themselves are
   complete since J3 (17 deps, SHA-256).
2. Windows hardware trial-encode (MF/NVENC/QSV/AMF) on a real GPU
   host; MSVC/vcpkg variant only if a shipping ABI decision needs it.
3. Licence scan (e.g. ScanCode) + SBOM on every shipped artifact.
4. Trial-encode + golden-frame parity on REAL devices per platform;
   emulator/runner results are not hardware evidence.
5. Size/startup budget, symbol archiving, signing/notarization.
6. Counsel review: LGPL notices/source offer, H.264/HEVC/AAC patent
   position, libopenh264 terms.

Probe evidence (`smoke/PROBE_LOG.txt`, system ffmpeg): h264/hevc
nvenc/qsv/vaapi are *listed* but all FAIL trial-encode here (e.g. nvenc:
"Cannot load libcuda.so.1" — no GPU in prep env); videotoolbox/mediacodec/mf/
amf/libopenh264/libkvazaar ABSENT. This is exactly why probe = trial encode.
