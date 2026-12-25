# Shader preview parity (I2)

CPU reference (identical math to the GPU fragment shader) vs FFmpeg
export filtergraph, same graph (`b37e13d977df1042`), testsrc2
320x240, one frame.

- Full graph (crop + warm preset 0.8 + EQ + transform
  scale/rotate/opacity + post EQ): mean abs diff
  6.311/255, max 255.0,
  PSNR 19.59 dB. Budget
  12.0 mean abs diff.
- Colour only (preset + EQ, no geometry): mean abs diff
  1.057/255, PSNR
  39.81 dB.
- Control (wrong preset, mono): mean abs diff
  61.162/255 — the measurement
  detects divergence.

Residuals: FFmpeg eq LUT rounding, lanczos (export) vs bilinear
(preview) resampling under rotation, YUV420 chroma subsampling in
export vs RGB texture in preview.

NOT RUN: real GPU/device execution of the shader. This proves the
math, not a device frame.
