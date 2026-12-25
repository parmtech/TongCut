# tongcut_media

Pure-Dart media layer of TongCut (blueprint slice S5). Zero platform
dependencies, zero pub dependencies. The platform/FFmpeg layer runs
ffprobe and executes jobs; the gallery/file picker is platform UI.
This package is the testable logic around them.

## What's here

- **Model** — `ProbedMediaAsset`, `MediaProbe`, `VideoStreamInfo`,
  `AudioStreamInfo`, `SourceFingerprint`: kind (video/audio/image),
  duration, stored + display (rotation-applied) dimensions, fps,
  codecs/profiles, colour/HDR flags, VFR flag, cover art, full stream
  summary. `toCoreMediaJson()` emits the exact map shape core's
  `MediaAsset.fromJson` expects, without depending on core (the name
  is `ProbedMediaAsset` so both packages can be imported together).
- **Probe parsing** — `FfprobeParser` turns
  `ffprobe -show_format -show_streams -of json` output into a
  `MediaProbe`. Classification: moving video > audio (attached
  picture = cover art, never video) > still image; animated
  gif/webp with frames+duration is video. Rotation from display
  matrix side data or legacy `rotate` tag; fps from
  `avg_frame_rate` (rational-parsed, `0/0` stays unknown); corrupt /
  stream-less / subtitle-only input throws `ProbeException` with a
  user-honest reason.
- **Jobs** — `MediaJob` state machine (queued/running/succeeded/
  failed/cancelled, monotonic progress, retry) over sealed specs
  `ThumbnailSpec` / `WaveformSpec` / `ProxySpec`, each with a
  canonical identity string. `MediaJobPlanner` decides which jobs an
  asset needs (thumbnail for video/image/cover art, waveform when
  audio exists, proxy when `needsProxy` — long side > 1920 by
  default), de-duplicates against existing jobs, clamps thumbnail
  time inside short clips, and computes filmstrip times.
- **Cache** — `MediaCacheKey` (source identity + spec → stable
  FNV-1a hash, filesystem-safe file name; identity verified on
  lookup so collisions miss, never serve wrong) and `MediaCache`
  index: byte + entry capacity, LRU eviction, expired-first,
  pinned entries never evicted (over-capacity reported honestly),
  oversize single entry rejected, per-asset removal, JSON
  persistence shape.
- **Import validation** — `ImportValidator`: pre-probe extension
  gate (known media pass; subtitles/LUTs/fonts/projects rejected
  with directions to the right import path; unknown extension warns,
  probe decides) and post-probe gate (zero duration rejected; VFR,
  HDR, heavy/unknown codec, surround mixdown, extra audio/subtitle
  tracks, extension mismatch warned — never a false guarantee about
  device decode). Duplicate detection by strong fingerprint only.

## Not here (platform / later slices)

Running ffprobe/FFmpeg, generating thumbnails/waveforms/proxies,
cache files on disk, gallery/file picker, permissions, content-URI
handling — platform layer. No `AiProvider` (core owns the hook; AI
is Phase 5).

## Tests

Plain runner, no `package:test` needed:

```sh
dart analyze .
dart test/run_tests.dart
```

Suites: model, ffprobe, jobs, cache, import. Hand-written ffprobe
fixture strings cover rotated phone video, VFR, MP3 cover art,
animated gif, multi-track MKV; `test/fixtures/*.json` is real
ffprobe output generated locally with ffmpeg testsrc/sine (see
`test/fixtures/README.md` for the exact commands).
