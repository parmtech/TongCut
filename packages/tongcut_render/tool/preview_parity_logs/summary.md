# Preview parity measurement

CPU reference (= shader math) vs FFmpeg export, synthetic 320x240 synthetic frame (chroma: synthetic green-screen frame). Tolerance for shader-carried effects: mean abs diff <= 4.0/255. Device GPU execution NOT RUN.

| Case | Mean abs diff /255 | Max | Route |
|---|---|---|---|
| blurSigma2 | 2.325 | 36.0 | shader |
| blurSigma6 | 3.908 | 36.0 | shader |
| maskCircle | 1.252 | 107.0 | shader |
| maskRect | 1.506 | 109.0 | shader |
| maskLinear | 1.142 | 112.0 | shader |
| maskPolygon | 1.011 | 93.0 | shader |
| maskBrush | 1.02 | 38.0 | shader |
| chromaNoDespill | 1.504 | 69.0 | shader |
| chromaGreenDespill | 1.223 | 54.0 | shader |
| chromaGreenDespillExpand | 1.182 | 53.0 | shader |
| chromaBlueDespill | 1.119 | 40.0 | shader |
| chromaBlueDespillExpand | 1.097 | 40.0 | shader |
| vignette50Sharpen50 | 1.776 | 86.0 | shader |
| vignette50 | 1.769 | 87.0 | shader |
| sharpen50 | 1.639 | 112.0 | shader |
| rangeBlurSigma4 | 0.57 | 22.0 | shader |
| rangePresetWarm | 0.752 | 4.0 | shader |
| grain50PatternDiff | 19.167 | 150.0 | shader grain (pattern diff recorded, not budgeted) |
| grain50ChannelStds | 0.369 | 0 | shader grain per-channel std (budgeted 1.5, slice F YUV-plane model) |
| grain50Stats | 0.252 | 2.403 | shader grain stats (std delta budgeted 1.5, mean delta recorded = YUV bias; model std 16.84, export std 17.09) |
| hslExtremeSixBand | 1.575 | 57.0 | shader |
| advancedGradeNoHsl | 2.163 | 104.0 | shader (combined-grade breakdown, budgeted slice F) |
| hslModerateBands | 1.398 | 110.0 | shader |
| advancedGradeBakedExtremeHsl | 2.505 | 104.0 | shader (combined grade budgeted slice F) |
| lutGradeBaked | 1.553 | 111.0 | shader |
| denoiseBilateralS6 | 1.954 | 113.0 | shader |
| denoiseBilateralS10 | 2.114 | 88.0 | shader |
| denoiseBilateralS20 | 2.415 | 54.0 | shader |
| canvasBlurBackground | 1.867 | 104.0 | shader |
| wholeFrameAdjustment | 1.145 | 7.0 | shader |
