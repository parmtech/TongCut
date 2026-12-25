# tongcut_export (S8 + S10)

Pure-Dart, zero-dependency export + audio layer for TongCut.

## What's here

| File | Contents |
|---|---|
| `lib/src/presets.dart` | Export presets: 720p/1080p/2K/4K tiers, 24–60 fps (offered 24/25/30/50/60), H.264/H.265/VP9/AV1, recommended + custom bitrates, MP4/MOV/WebM/GIF/MP3/WAV containers (container/codec honesty enforced), platform sizes 9:16 / 16:9 / 1:1, size estimation, JSON round-trip, 15 built-in presets |
| `lib/src/encoder_matrix.dart` | LGPL-clean encoder matrix (I3): H.264/H.265/VP9/AV1 hardware+software catalogue per platform with licences, exact `ffmpeg -encoders` parsing, trial-encode-aware selection (listed ≠ proven; GPL libx264/libx265 forbidden and never selected) |
| `lib/src/capability.dart` | Honest capability check against an `EncoderProbeResult` model: `ok` / `warn` / `refuse` with coded issues (missing encoder, frame/fps/bitrate over max, software-only, H.265/MOV compatibility, storage) and a downgrade-ladder `suggestedFallback`. An unknown/unrun probe is a **warning, never an OK** |
| `lib/src/job_queue.dart` | Export job queue state machine: queued/running/paused/completed/failed/cancelled, monotonic progress, pause/resume, cancel, failure + bounded retry, priority+FIFO, `maxConcurrent`. **Gallery rule:** jobs write to `<final>.part`; only `complete()` (progress must be 1.0) promotes temp→final and makes output gallery-visible; cancel/failure mark the partial for deletion |
| `lib/src/ffmpeg_args.dart` | Preset (+ audio chain) → FFmpeg argument list (no shell): scale/pad/setsar/fps, matrix-selected encoder (LGPL-clean software fallback libopenh264/libkvazaar/libvpx-vp9/libsvtav1; GPL encoders refused) + `hvc1` tag, bitrate/maxrate/bufsize, AAC or Opus (WebM), `+faststart` (MP4/MOV), GIF (`-an`, loop), MP3 (libmp3lame), WAV (pcm_s16le). `encodingArgs()` tail is split out for non-file inputs (lavfi, render filtergraph) |
| `lib/src/audio.dart` | Audio model: volume keyframe envelope (linear/smooth/hold, `volume` expression with escaped commas), fade in/out curves (linear/equal-power/exponential/logarithmic → `afade`), ducking gain + attack/release smoothing (→ `sidechaincompress`, two-input), EQ bands (peaking/shelves → `equalizer`/`lowshelf`/`highshelf`) + presets, loudness targets (−14/−16/−23 LUFS → `loudnorm`) with honest true-peak cap, voice effects (pitch semitones via asetrate/aresample/atempo, echo via `aecho`), noise reduction (strength → `afftdn`, capped at 24 dB) + optional high-pass. `AudioChain` composes them in signal order |

Preview/export parity: preview evaluates the same `evaluate`/`gainAt`
maths; export embeds the generated filter chain. One documented
divergence: smooth keyframe interpolation is approximated by the linear
FFmpeg expression (max gap is the smoothstep/linear difference
mid-segment).

## Verify

```sh
dart pub get --offline
dart analyze                 # clean
dart run test/run_tests.dart # plain runner, exact tally
dart run tool/smoke_export.dart
# Synthetic-media integration: trial-probe matrix, real encode per
# codec, ffprobe verify + full decode (see native/ffmpeg/ENCODER_MATRIX.md)
dart run tool/integration_export.dart --platform linux --require vp9,av1
```

The smoke tool exports a real 2 s `testsrc2` + sine tone with generated
args via the system FFmpeg, probes the result with ffprobe (codec,
dimensions, fps, sample rate, duration, size), and logs everything to
`tool/smoke_logs/smoke_export.log`. It also runs the capability checker
against a probe parsed from `ffmpeg -encoders` — max frame/fps/hardware
stay unknown there, so the verdict is honestly `warn`.

## NOT RUN / not in this package (platform layer)

- **Background OS export** (WorkManager / BGTaskScheduler / foreground
  service): the queue model decides state; the platform runs it.
- **Device encoders** (MediaCodec / VideoToolbox hardware probing and
  encoding): the platform fills in `EncoderProbeResult`; this package
  only judges it. The smoke test uses system FFmpeg software encoders.
- Gallery publishing itself: the model only gates *when* promotion is
  allowed (`PendingFileAction`); the platform performs the file move
  and media-store insert.
- Two-pass `loudnorm` (measured values) and two-pass GIF palette:
  single-pass filters are generated; measured refinement is a
  platform-layer option.
