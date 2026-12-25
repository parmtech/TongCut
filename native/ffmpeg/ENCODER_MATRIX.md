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
  **Kvazaar** (BSD-3, optional dep, off until quality/speed evaluated).
  Otherwise H.264/H.265 are hardware-encoded.
- VP9 software = **libvpx** (BSD-3). AV1 software = **SVT-AV1** (BSD-3 +
  patent grant), libaom (BSD-2) as slow alternative.
- Codec *patent* licensing (H.264/HEVC/AAC pools) is separate from these
  copyright licences and remains an owner/counsel item.

## Matrix (candidate ladder per platform, hardware first)

| Codec | Android | iOS / macOS | Windows | Linux | Software fallback |
|---|---|---|---|---|---|
| H.264 | `h264_mediacodec` | `h264_videotoolbox` | `h264_mf`, `h264_nvenc`, `h264_qsv`, `h264_amf` | `h264_vaapi`, `h264_nvenc`, `h264_qsv`, `h264_v4l2m2m` | `libopenh264` |
| H.265 | `hevc_mediacodec` | `hevc_videotoolbox` | `hevc_mf`, `hevc_nvenc`, `hevc_qsv`, `hevc_amf` | `hevc_vaapi`, `hevc_nvenc`, `hevc_qsv`, `hevc_v4l2m2m` | `libkvazaar` (optional) |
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
colorchannelmixer`); `drawtext` still needs the `ass` dep. Known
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

## Proven vs NOT RUN (2026-12-25, I3)

- **Linux x86_64: LGPL build proven locally** — pinned 9.1 source
  (PGP + SHA-256 verified), `build-linux.sh --with-programs`, deps
  opus/lame/vpx/openh264/svtav1/ass/webp/zlib + VAAPI compiled in;
  `check-no-gpl.sh` passed on the configured build. Integration export
  with the built binary: see `smoke/INTEGRATION_LOG.txt`.
  VAAPI/NVENC/QSV trial-encode on this host: **FAIL** (no GPU/render
  node) — recorded, not hidden. Hardware encode proof needs a GPU host.
- **Android: script implemented, build NOT RUN** (no NDK in prep env);
  CI job builds arm64-v8a native+MediaCodec. Device MediaCodec proof
  NOT RUN (needs real device; emulator does not count as HW evidence).
- **macOS / iOS: scripts implemented, NOT RUN** (no Xcode on prep host);
  CI macos job builds macOS arm64 + iOS device-arm64 (native+VT) and
  trial-encodes VideoToolbox on the runner. Real-device proof NOT RUN.
- **Windows: script implemented, NOT RUN** (no MSVC/MSYS2 in prep env);
  CI windows job is dry-run + script validation until the MSYS2/MSVC
  deps prefix lands. MediaFoundation proof NOT RUN.

External deps are pinned in `DEPS_PIN.txt` (TODO rows = not yet pinned;
distro packages in CI are a bootstrap and their exact versions must be
recorded in the build artifact). Android/iOS/macOS/Windows default to
native+hardware only until per-platform deps cross-builds land — VP9/AV1
software and OpenH264 fallback arrive with those deps, per platform,
and the matrix records absence honestly until then.
