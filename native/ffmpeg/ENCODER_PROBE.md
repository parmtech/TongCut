# Encoder probe design (H.264 / H.265 hardware-first)

Listing ≠ working: many HW encoders enumerate but fail on open (driver, session
limit, resolution/profile caps). Probe = **trial encode**, cached, with fallback.

## Candidate order (per codec; first PASS wins, user can override in export UI)
- iOS/macOS: `h264_videotoolbox`, `hevc_videotoolbox` → libopenh264 (H.264) / libkvazaar? (HEVC, if enabled)
- Android: `h264_mediacodec`, `hevc_mediacodec` (prefer surface input; query
  MediaCodecList caps natively for profile/level/max res/fps/bitrate) → libopenh264
- Windows: `h264_mf`/`hevc_mf` (MediaFoundation), `h264_nvenc`/`hevc_nvenc`,
  `h264_qsv`/`hevc_qsv`, `h264_amf`/`hevc_amf` → libopenh264
- Linux: `h264_vaapi`/`hevc_vaapi`, `*_nvenc`, `*_qsv` → libopenh264
- Explicitly absent by licence design: libx264, libx265. If all HW fails and
  software fallback unavailable/too slow: fail export with a clear message and
  offer VP9/AV1 — never silently change codec.

## Probe procedure (native, in-app; `scripts/probe-encoders.sh` is the desktop/CI analogue)
1. Enumerate: `avcodec_find_encoder_by_name` for candidates + platform caps API
   (MediaCodecList / VTCompressionSession properties / MF transforms / VAAPI profiles).
2. Trial: open encoder at target res/fps/profile (e.g. 1920×1080@30 High, and
   separately 3840×2160 if export preset needs it), encode 10 synthetic frames,
   flush, verify packets + SPS/PPS (or VPS) present. Timeout 5 s per candidate,
   on a worker thread; any error/timeout = FAIL for that (codec,res,profile) tuple.
3. Record caps: max width/height/fps, profiles, B-frame support, bitrate range,
   colour (BT.709/2020, 10-bit HEVC Main10), surface/zero-copy input support.
4. Cache keyed by (device model, OS build, GPU/driver, FFmpeg version); invalidate
   on OS/driver/FFmpeg change. Cache failures too (avoid re-probing broken drivers
   every export), with TTL/manual "re-detect" in settings.
5. Export path uses probed tuple only; if encoder dies mid-export, one automatic
   retry down the ladder, then surface error with encoder name + log excerpt.

## Quality/UX notes
- HW encoders: bitrate-controlled (no CRF); map quality presets → bitrate tables
  per res/fps/codec, validated by VMAF/PSNR on CI sample clips. Warn that HW
  H.264 at low bitrate < x264 quality — presets must compensate, not pretend parity.
- B-frames/reorder: enable where probed; keep GOP = 2 s default, keyframe on scene cut if supported.
- Colour: tag output bt709 (or bt2020/HLG for HDR HEVC) explicitly; probe 10-bit separately.
- Concurrency: cap simultaneous HW sessions (mobile often 1–2); queue exports.

## CI/device matrix required (NOT RUN in prep)
Real devices: Pixel + Samsung (Android), iPhone + iPad, Mac arm64/intel,
Windows NVIDIA/Intel/AMD, Linux VAAPI. Record PASS/FAIL per tuple in repo;
emulator results do not count as HW evidence.
