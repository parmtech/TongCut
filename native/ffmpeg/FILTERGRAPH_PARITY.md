# Filtergraph translation — preview/export parity

Rule: **one timeline IR → one filtergraph builder**. Preview and export differ
only by an inserted scale (and encoder), never by re-implemented effects.

## Design
- Timeline IR (tracks, clips, trims, transforms, effects with typed params) is
  compiled by a single builder to an FFmpeg filtergraph string + input map.
  The same string is used for: preview frames (libavfilter, low res),
  export (libavfilter, full res), thumbnails, and golden tests.
- Preview: insert `scale=W:H:flags=bilinear` at each source (proxy factor,
  e.g. 540p) and cap fps if needed. Effect params are resolution-independent:
  crop/pad/overlay coordinates stored normalized (0–1) and multiplied by the
  current canvas size at build time; blur radius etc. scaled by proxy factor.
- Effects mapping (IR → filter): crop→`crop`, colour→`colorbalance`+`curves`+`hue`/`lut3d` (GPL `eq` absent, J1),
  transform→`scale,pad,rotate`, mask/chroma→`chromakey`+`overlay`,
  transition→`xfade` (video) + `acrossfade`, speed→`setpts`+`atempo`,
  volume/fade→`volume,afade`, text/subtitles→`subtitles`/`ass` (libass) or
  app-rendered overlay PNGs (preferred for exact font match), stabilization/
  blur→`gblur`, denoise→`nlmeans` (GPL `boxblur`/`hqdn3d` absent, J1;
  vidstab is GPL — excluded; use app-side gyro/
  OpenCV-free alternative or accept weaker denoise, flag in feature matrix).
- Colour management: decode to a working space explicitly (`scale` with
  in/out colour metadata, `format=yuv420p`/`yuv420p10le`), tag encoder output
  bt709/bt2020. Preview surface conversion must use the same matrix/range —
  mismatched range (tv/pc) is the classic "export looks washed out" bug.
- Time: single timebase (1/90000 or fps-based), `settb`+`setpts` per clip,
  trim in frames at timeline fps; audio resampled once (`aresample=48000`),
  loudness via `loudnorm` two-pass for export, single-pass approx for preview
  (documented, meter-only difference).
- Determinism: fixed filter order, no wall-clock/random in graph; same IR +
  same FFmpeg pin ⇒ byte-comparable graph string (snapshot-tested in CI).

## GPU preview caveat
If preview later moves to GPU shaders for speed, each shader must replicate the
libavfilter formula (colorbalance brightness / curves contrast /
  hue saturation math, J1) and pass
golden-frame diff vs the filtergraph; until then, libavfilter preview is the
parity reference. Do not ship a shader effect with no filtergraph equivalent.

## Verification (CI, NOT RUN in prep beyond smoke)
- Golden frames: fixed IR fixtures → export frame PNGs at t=0/mid/end per
  platform; PSNR/SSIM vs reference above threshold; preview frame vs downscaled
  export frame diff.
- Historical smoke proved a `crop+eq` graph on system FFmpeg 9.1; `eq`
  is GPL and absent from the LGPL build, so J1 replaced it (above).
  J1 compositing (overlay/drawtext/amix) is covered by
  `apps/tongcut/test/compositing_test.dart` (synthetic media,
  ffprobe + pixel + audio-level checks).
- Fuzz IR→graph builder for escaping (paths, text, lut filenames) — use
  filtergraph file / args array, never shell interpolation.
