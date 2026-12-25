# S7 preview/export parity — measured evidence

Generated: 2026-12-25T10:26:47.702281Z by `dart tool/parity_check.dart`
FFmpeg: ffmpeg version 9.1 Copyright (c) 2000-2026 the FFmpeg developers
Graph hash: `9d6bdcd42a5c22d5` (export and preview compiled from this
identical graph; filter sequences equal: true)

Graph: testsrc 640x360 + sine 440 Hz, 2 s; crop 5% inset, vivid preset
@0.8, EQ b=0.05 c=1.1 s=1.2, transform scale 0.9 / rotate 5 deg /
opacity 0.95 over #101418, text placeholder, audio volume 0.8 with
0.3 s fade-in / 0.4 s fade-out.

Method: export rendered at 640x360, preview at proxy 0.5 (320x180);
t=1.0 s frames extracted, proxy frame upscaled to 640x360 (lanczos),
compared with FFmpeg ssim / psnr / signalstats-on-difference.

| Metric | Value |
|---|---|
| SSIM All (export vs upscaled proxy) | 0.878569 |
| SSIM Y | 0.86254 |
| SSIM All (export vs itself, sanity) | 1.0 |
| PSNR average (dB) | 23.534418 |
| Mean abs diff Y / U / V (0-255) | 5.07962 / 3.32854 / 4.38868 |
| Audio mean volume export / preview (dB) | -24.2 / -24.2 |
| SSIM resampling baseline (export down/up, context) | 0.978086 |
| Plane means Y/U/V export | 101.985 / 131.496 / 124.188 |
| Plane means Y/U/V preview (upscaled) | 102.626 / 131.314 / 124.316 |
| Criterion | SSIM >= 0.85, plane-mean diffs <= 2.0, self-SSIM = 1 |
| Result | PASS |

The residual difference is proxy-resolution rasterization (rotation,
text) + resampling + encoding; the baseline row is the loss from
merely downscaling the finished export frame to proxy size and back.
The effect chain itself is identical by construction (one IR, one
compiler — see lib/src/preview.dart), which is the parity proof; the
numbers above are the measured correspondence sanity check.

NOT RUN: GPU shader preview is platform-layer work and is not implemented or verified in tongcut_render. This descriptor is the contract it must match; do not claim GPU preview = export until the platform layer passes a parity test against it.

Logs: commands.log, filtergraph_export.txt, filtergraph_preview.txt,
graph.json, results.json, ffmpeg_*.log in this directory. Media
binaries are not kept (temp dir, deleted unless --keep-media).
