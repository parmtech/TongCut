# Preview parity measurement

CPU reference (= shader math) vs FFmpeg export, synthetic 320x240 synthetic frame (chroma: synthetic green-screen frame). Tolerance for shader-carried effects: mean abs diff <= 4.0/255. Device GPU execution NOT RUN.

| Case | Mean abs diff /255 | Max | Route |
|---|---|---|---|
| blurSigma2 | 2.325 | 36.0 | shader |
| blurSigma6 | 3.908 | 36.0 | shader |
| maskCircle | 1.252 | 107.0 | shader |
| maskRect | 1.506 | 109.0 | shader |
| maskLinear | 1.142 | 112.0 | shader |
| chromaNoDespill | 1.504 | 69.0 | shader |
| chromaDespillModelVsExport | 2.785 | 108.0 | FFmpeg graph still (labelled) |
| vignette50Sharpen50 | 1.776 | 86.0 | shader |
| vignette50 | 1.769 | 87.0 | shader |
| sharpen50 | 1.639 | 112.0 | shader |
| rangeBlurSigma4 | 0.57 | 22.0 | shader |
| rangePresetWarm | 0.752 | 4.0 | shader |
| grain50ModelVsExport | 17.354 | 134.0 | FFmpeg graph still (labelled) |
