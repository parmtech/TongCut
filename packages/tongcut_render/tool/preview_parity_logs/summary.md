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
| chromaGreenDespill | 1.223 | 54.0 | shader |
| vignette50Sharpen50 | 1.776 | 86.0 | shader |
| vignette50 | 1.769 | 87.0 | shader |
| sharpen50 | 1.639 | 112.0 | shader |
| rangeBlurSigma4 | 0.57 | 22.0 | shader |
| rangePresetWarm | 0.752 | 4.0 | shader |
| grain50PatternDiff | 15.565 | 149.0 | shader grain (pattern diff, amplitude matched) |
| advancedGradeBakedExtremeHsl | 24.294 | 113.0 | shader (HSL model diff measured, not budgeted) |
| lutGradeBaked | 1.553 | 111.0 | shader |
| denoiseBilateralS6 | 3.373 | 114.0 | shader |
| denoiseBilateralS10 | 2.845 | 102.0 | shader |
| denoiseBilateralS20 | 3.894 | 109.0 | shader |
| canvasBlurBackground | 1.867 | 104.0 | shader |
| wholeFrameAdjustmentApprox | 1.145 | 7.0 | shader |
