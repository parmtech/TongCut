# TongCut status — 2026-12-25 (execution day 1)

Blueprint: docs/BLUEPRINT.md (19 slices S0–S18). Own code/assets, CapCut-inspired UX only. AI skipped, hooks ready.

## Merged to main
| Slice | PR | Evidence |
|---|---|---|
| S0 repo clean | #42 | PRs enabled, 33 archive tags + legacy/android-alpha, 26 old issues closed, 18 slice issues created, no branches deleted |
| S1 Flutter scaffold | #61 | CI: analyze+test, Linux, Android APK, Windows builds SUCCESS. macOS/iOS queued→cancelled twice (runner queue) = NOT RUN, issue #44 open; owner has Mac + Apple/Android developer accounts |
| S2 tongcut_core | #62 | analyze clean, 72/72 tests, 390 assertions |
| S3 FFmpeg plan | #63 | LGPL pin/plan/probe/parity design; cross builds NOT RUN, issue #45 open |
| S4+S6 shell+timeline | #71 | design system, responsive shell, timeline widget on core; flutter test 24/24; CI linux/android/windows success |
| S5 tongcut_media | #64 | 71/71 tests, 349 assertions |
| S7 tongcut_render | #65 | 41/41 tests; parity SSIM self 1.0, proxy-vs-full 0.878569 |
| S8+S10 export/audio | #66 | 62/62 tests, 376 assertions, ffmpeg smoke |
| S9 text/captions | #67 | 32/32 tests, 208 assertions, SRT round-trip |
| S11 motion | #68 | 54/54 tests, 1837 assertions |
| S12+S13 colour/masks | #69 | 60/60 tests, 466 assertions |
| S14 track/stabilize | #72 | 26/26 tests, 287 assertions |
| S15+S16 beauty/templates | #70 | 189 assertions; model only |
| S17 l10n/a11y | #73 | EN/PA/HI catalog, 110 tests |
| S18 release docs | #74 | signing/store/privacy/licence/beta drafts |
| I2 GPU shader preview | #78 | fragment shader from export graph, CPU reference fallback, parity measured |
| I1 E2E UI wiring | #79 | core+media+render+export wired into Flutter editor: real import (ffprobe+validation) → timeline split/trim/reorder + undo/redo → preview (FFmpeg frame through I2 GPU shader widget, same graph/hash as export) → FFmpeg export (preset, capability check, progress/cancel, temp→final promotion). Linux/desktop via system FFmpeg; widget E2E + real-FFmpeg synthetic integration test in CI |

| J3 Windows+deps+H.265 | PR (feat/j3-windows-deps) | Windows real MSYS2 UCRT64 FFmpeg build in CI (MF/NVENC/QSV/AMF compiled in, software encoders trial-required), DEPS_PIN.txt fully pinned (17 deps, SHA-256, no TODO), kvazaar 2.3.1 H.265 software fallback on by default (local eval: 640x360 30f in 0.74s ~41fps; CI trial + Linux H.265 export required). HW encode on real Windows GPU: NOT PROVEN |

## Honest remaining (not claimed)
1. App integration on device: I1 wires import→edit→preview→export on Linux/desktop (system FFmpeg). Android/iOS still need bundled native FFmpeg (S3) + file picker/gallery + device proof — NOT RUN.
2. GPU shader preview: I2 implemented (fixed fragment shader + uniforms from the export graph, CPU reference fallback, app widget in editor stage; colour parity 1.06/255 mean abs diff vs FFmpeg export, shader compiles/paints headless) — real GPU/device frame parity and decoder-texture frame source still NOT RUN.
3. Native FFmpeg LGPL builds per platform in CI + device encoder matrix.
4. macOS/iOS build evidence (Mac available; CI runner queue cancelled twice).
5. Beauty landmark model (permissive licence) + GPU shaders + real-time device proof.
6. Real device matrix: low-end Android, Pixel/Samsung, iPhone/iPad, Windows, Mac, Linux.
7. Signed builds + store submission (accounts ready; keystore/certs never in repo).
8. Asset packs (own stickers/fonts/music/LUTs) with licence records; bundle Noto Sans Gurmukhi (OFL).

Slice issues stay open until their device/CI gate is proven, even where model+tests merged.
