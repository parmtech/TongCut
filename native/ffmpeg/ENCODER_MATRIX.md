# Encoder matrix — H.264 / H.265 / VP9 / AV1 (I3)

Source of truth in code: `packages/tongcut_export/lib/src/encoder_matrix.dart`
(catalogue + selection) and `scripts/common.sh` + `build-*.sh` (what each
platform build contains). This file is the human-readable record; if it
disagrees with the code, the code wins and this file is a bug.

## Licence rule that shapes everything

The pinned FFmpeg build is LGPL-clean: `--disable-gpl --disable-nonfree
--disable-version3 --disable-autodetect`. Therefore:

- `libx264` / `libx265` (GPL) are **forbidden**, never selected, and their
  presence in a probed build means it is not a TongCut build.
- H.264 software fallback = **OpenH264** (BSD-2). H.265 software fallback =
  **Kvazaar** (BSD-3, on by default since J3 after evaluation below).
  Otherwise H.264/H.265 are hardware-encoded.
- VP9 software = **libvpx** (BSD-3). AV1 software = **SVT-AV1** (BSD-3 +
  patent grant), libaom (BSD-2) as slow alternative.
- Codec *patent* licensing (H.264/HEVC/AAC pools) is separate from these
  copyright licences and remains an owner/counsel item.

## Matrix (candidate ladder per platform, hardware first)

| Codec | Android | iOS / macOS | Windows | Linux | Software fallback |
|---|---|---|---|---|---|
| H.264 | `h264_mediacodec` | `h264_videotoolbox` | `h264_mf`, `h264_nvenc`, `h264_qsv`, `h264_amf` | `h264_vaapi`, `h264_nvenc`, `h264_qsv`, `h264_v4l2m2m` | `libopenh264` |
| H.265 | `hevc_mediacodec` | `hevc_videotoolbox` | `hevc_mf`, `hevc_nvenc`, `hevc_qsv`, `hevc_amf` | `hevc_vaapi`, `hevc_nvenc`, `hevc_qsv`, `hevc_v4l2m2m` | `libkvazaar` |
| VP9 | `vp9_mediacodec` | — (no VT VP9 encoder) | `vp9_qsv` | `vp9_vaapi`, `vp9_qsv` | `libvpx-vp9` |
| AV1 | `av1_mediacodec` | — (no VT AV1 encoder in FFmpeg 9.1) | `av1_mf`, `av1_nvenc`, `av1_qsv`, `av1_amf` | `av1_vaapi`, `av1_nvenc`, `av1_qsv` | `libsvtav1`, `libaom-av1` |

Audio: AAC (native LGPL) for MP4/MOV, Opus (`libopus`, BSD-3) for WebM,
MP3 (`libmp3lame`, LGPL), WAV PCM, GIF (native).

Containers: MP4/MOV = H.264/H.265/AV1+AAC; WebM = VP9/AV1+Opus.
VP9-in-MP4 and H.264-in-WebM are refused by the preset model.

## GPL filters also absent

`eq`, `boxblur`, `hqdn3d` (and ~30 others) are GPL-licensed FFmpeg
filters; `--disable-gpl` removes them. Render/filtergraph code must use
LGPL alternatives: `colorbalance`/`curves`/`lut3d` instead of `eq`,
`gblur` instead of `boxblur`, `nlmeans` instead of `hqdn3d`. A filtergraph
naming a GPL filter will fail on the shipped build even though it works
on a distro GPL FFmpeg — parity tests must run against the LGPL build.

J1 (2026-12-26): render/colour/planner code now emits only the LGPL
chain — brightness `colorbalance` (equal values, measured uniform
shift `0.698*value`), contrast `curves` master line, saturation/hue
`hue`, blur `gblur`, denoise `nlmeans` — with GPL-name guard tests in
tongcut_render/tongcut_colour/app compositing tests. The filter
allowlist in `scripts/common.sh` also gained the LGPL compositing
filters the planner emits (`asetpts,adelay,apad,color,anullsrc,
colorchannelmixer`); `drawtext` needs the `ass` dep — K2 cross-builds it (plus lame/opus/openh264/kvazaar/vpx/svtav1) for Android arm64-v8a + x86_64 emulator and wires the bundled OFL font pack (`fontfile=`/`fontsdir=`, no fontconfig). Known
remaining allowlist gap: tongcut_colour adjustment chains can emit
`exposure`/`colortemperature`/`noise`, which are not yet in the
pinned allowlist — not claimed as shipped-build-safe.

## Detection: listed != working

Availability is established by **trial encode**, never by listing:
probe status per encoder is `absent | listed | trialPassed | trialFailed`.
Selection ladder: trial-passed hardware > trial-passed software >
(listed hardware > listed software, only if caller allows unproven).
Trial-failed hardware falls through to software. No usable encoder =
honest refusal for that codec; export must offer another codec, never
silently substitute. See `ENCODER_PROBE.md` for the native probe design
and `packages/tongcut_export/tool/integration_export.dart` for the CI
analogue (synthetic media -> real encode -> ffprobe verify -> full decode).

## Proven vs NOT RUN (I3 2026-12-25; J3/K1/K2 2026-12-26)

- **Linux x86_64: LGPL build proven locally** — pinned 9.1 source
  (PGP + SHA-256 verified), `build-linux.sh --with-programs`, deps
  opus/lame/vpx/openh264/svtav1/ass/webp/zlib + VAAPI compiled in;
  `check-no-gpl.sh` passed on the configured build. Integration export
  with the built binary: see `smoke/INTEGRATION_LOG.txt`.
  VAAPI/NVENC/QSV trial-encode on this host: **FAIL** (no GPU/render
  node) — recorded, not hidden. Hardware encode proof needs a GPU host.
- **Android: arm64-v8a + x86_64 emulator CI builds with K2 external
  deps** (ass/freetype/fribidi/harfbuzz, lame, opus, openh264,
  kvazaar, vpx, svtav1 cross-built from DEPS_PIN tarballs);
  emulator smoke proves drawtext/subtitles burn-in with the bundled
  OFL font, MP3 and software-encoder trial encodes on x86_64.
  Real-device arm64 execution + MediaCodec HW proof NOT RUN
  (emulator does not count as HW/device evidence).
- **iOS (K1, PR #87, merged): LGPL FFmpeg 9.1 device-arm64 +
  sim-arm64 CI-built**, staged as dynamic XCFrameworks, run
  in-process (serialised fftools, SIGINT cancel) with
  `h264_videotoolbox` export, PHPicker/Files import and Photos
  add-only save. ios-ffmpeg CI verifies unsigned device packaging
  contents and runs simulator XCTest (generate/probe/frame/export
  transcode+progress/Photos save). Real iPhone/iPad install,
  picker-by-hand, VideoToolbox on device silicon and thermal:
  NOT RUN. `hevc_videotoolbox` is compiled and probe-recognised
  only; HEVC end-to-end NOT RUN.
- **macOS: app bundling NOT DONE.** CI builds the unsigned macOS
  app (build evidence only); FFmpeg is not bundled into the macOS
  app and the gateway uses the system PATH. No macOS run/export
  recorded; real-device proof NOT RUN.
- **Windows (J3): real MSYS2 UCRT64 build in CI**
  (`windows-lgpl-build` job): MSYS2 packages for
  opus/lame/vpx/openh264/svtav1/dav1d/ass/webp/zlib/amf-headers
  (exact versions recorded in the artifact), kvazaar +
  nv-codec-headers + libvpl built from `DEPS_PIN.txt` pins
  (SHA-256 verified), MediaFoundation/D3D11VA + NVENC/QSV/AMF
  compiled in, licence gate on the built binary, software encoders
  (libopenh264/libkvazaar/libvpx-vp9/libsvtav1) required to
  trial-pass. MF/NVENC/QSV/AMF trial-encode on the GPU-less runner
  is recorded, not required — hardware proof still needs a real
  Windows GPU host: **NOT PROVEN** until then. MSVC/vcpkg build:
  NOT RUN (script flag kept, UCRT64 is the proven path).

## Kvazaar evaluation (J3)

Pinned kvazaar 2.3.1 built from source (SHA-256 verified) on the
Linux prep host: standalone CLI encoded 640x360 testsrc2, 30 frames
at 30 fps in 0.74 s wall (~41 fps, default settings, 1.28 Mbps,
avg QP 24.2); ffprobe confirms HEVC Main yuv420p output. That is
fast enough for a software H.265 fallback at preview/export sizes
users will actually pick when no hardware HEVC exists, and it is
BSD-3 so the LGPL-clean posture holds. Quality vs hardware HEVC /
libx265 was NOT benchmarked (no PSNR/SSIM sweep) — default QP
settings only; tune before claiming quality parity. CI additionally
trial-encodes `libkvazaar` inside the pinned FFmpeg build on Linux
and Windows and requires H.265 in the Linux synthetic-export
integration, which is the export-path proof.

External deps are pinned in `DEPS_PIN.txt` (17 deps, version + URL +
SHA-256, no TODO rows; `check-deps-pin.sh` gates CI). Distro/MSYS2
packages in CI are a bootstrap: exact versions recorded in the build
artifact, and they may differ from the pins — shipping builds must
source-build at the pins (or a matching vcpkg baseline), which is
still a release gate. Android (K2) and iOS (K1) per-platform deps
cross-builds have landed as recorded above; macOS bundling has not.
