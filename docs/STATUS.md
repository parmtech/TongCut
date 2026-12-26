# TongCut status — 2026-12-26 (S0–S18 + I1–I4 + J1–J4 + K2/K3/K4 + L1/L2/L3 merged; K1 iOS FFmpeg in PR #87, hand-merged with L1+L2+L3)

Blueprint: docs/BLUEPRINT.md (19 slices S0–S18, then integration
I1–I4). Own code/assets, CapCut-inspired UX only. AI skipped,
hooks ready. This file is the truth record: **proven** means
executed and measured as stated; everything else is **NOT RUN**
and must not be claimed. Device evidence: docs/DEVICE_MATRIX.md.

## Merged to main

| Slice | PR | Evidence (exact, as recorded at merge) |
|---|---|---|
| S0 repo clean | #42 | PRs enabled, 33 archive tags + legacy/android-alpha, 26 old issues closed, 18 slice issues created, no branches deleted |
| S1 Flutter scaffold | #61 | CI analyze+test, Linux, Android APK, Windows builds SUCCESS. macOS/iOS then queue-cancelled twice = NOT RUN at S1 (superseded by I4 build evidence below) |
| S2 tongcut_core | #62 | analyze clean, 72/72 tests, 390 assertions |
| S3 FFmpeg plan | #63 | LGPL pin/plan/probe/parity design; cross builds NOT RUN then (superseded in part by I3) |
| S4+S6 shell+timeline | #71 | design system, responsive shell, timeline widget on core; flutter test 24/24; CI linux/android/windows success |
| S5 tongcut_media | #64 | 71/71 tests, 349 assertions |
| S7 tongcut_render | #65 | 41/41 tests; parity SSIM self 1.0, proxy-vs-full 0.878569 |
| S8+S10 export/audio | #66 | 62/62 tests, 376 assertions, ffmpeg smoke |
| S9 text/captions | #67 | 32/32 tests, 208 assertions, SRT round-trip |
| S11 motion | #68 | 54/54 tests, 1837 assertions |
| S12+S13 colour/masks | #69 | 60/60 tests, 466 assertions |
| S14 track/stabilize | #72 | 26/26 tests, 287 assertions |
| S15+S16 beauty/templates | #70 | 189 assertions; model only |
| S17 l10n/a11y | #73 | EN/PA/HI catalog (82 keys × 3), 110 tests; a11y checklist only |
| S18 release docs | #74 | signing/store/privacy/licence/beta drafts |
| I4 beauty pipeline + device matrix + signed-build/store configs | #77 | beauty existing suite 189/189, synthetic pipeline suite 128/128, release-config validator 137/137 (planted-secret negative test fails as designed); macOS release + iOS `--no-codesign` CI builds pass (build evidence only) |
| I2 GPU shader preview | #78 | render 63/63 tests, 173 assertions; app flutter test 30/30; CPU-reference vs FFmpeg parity: colour-only mean abs diff 1.06/255 (PSNR 39.81 dB), full graph 6.31/255 (19.59 dB), wrong-preset control 61.16/255 |
| I1 E2E UI wiring | #79 | import (ffprobe+validation) → split/trim/reorder + undo/redo → preview (same render graph/hash as export) → FFmpeg export (capability check, progress/cancel, temp→final). flutter test 32 pass / 0 fail / 0 skip incl. real-FFmpeg synthetic integration (1280×720 export verified by ffprobe). Linux/desktop via system FFmpeg |
| I3 LGPL FFmpeg + encoder matrix | #80 | FFmpeg 9.1 tarball PGP+SHA-256 verified; Linux x86_64 LGPL build proven; synthetic export on built binary: H.264 (OpenH264), VP9, AV1 PROVEN, H.265 NOT PROVEN on that host; Dart 73/73, 503 assertions; GPL encoders refused |
| J2 Android bundled FFmpeg + picker | #83 | LGPL FFmpeg arm64-v8a CI-built + staged into jniLibs (libffmpeg.so/libffprobe.so executables + unversioned LGPL libs, licence assets in APK), gateway runs bundled binaries with h264_mediacodec export, gallery/Files picker import (copy to app-private), MediaStore Movies/TongCut publish; x86_64 emulator smoke + instrumented bridge tests in android-ffmpeg CI; real device NOT RUN — docs/ANDROID_FFMPEG.md |
| J4 docs truth + device smoke harness | #81 | AGENTS/README/STATUS corrected to Flutter era; `tools/device_smoke/` synthetic-media + checklist automation with self-tests in CI. Harness proven on Linux CI host only — **no device run** |

| J1 compositing + LGPL filters | merged | Export planner composites overlay/additional-video (`overlay`), text/caption (`drawtext`), sticker-with-media, audio + overlay audio (`adelay`+`amix`, mute/solo); preview lists same layers at playhead. GPL `eq`/`boxblur`/`hqdn3d` replaced: `colorbalance`/`curves`/`hue`, `gblur` (BlurNode), `nlmeans` (DenoiseNode); shader/CPU math updated (blur/denoise shader-unsupported). Local tallies: render 68/68 (214 assertions), colour 60/60 (469), app flutter 42/42 on locally rebuilt LGPL FFmpeg 9.1 (synthetic compositing export ffprobe+pixel+RMS verified); shader parity colour-only meanAbs 1.004/255, full 6.583/255 |

| J3 Windows build + deps pin + H.265 | #82 | Windows real MSYS2 UCRT64 FFmpeg 9.1 LGPL build in CI: MF/D3D11VA + NVENC/QSV/AMF compiled in, licence gate pass, software encoders (libopenh264/libkvazaar/libvpx-vp9/libsvtav1) trial-required and probe passed on windows-latest; DEPS_PIN.txt 17 deps pinned version+URL+SHA-256, zero TODO, check-deps-pin gates CI; kvazaar 2.3.1 H.265 software fallback default on Windows+Linux (local eval 640x360 30f in 0.74s ~41fps; Linux CI H.265 synthetic export required). MF/NVENC/QSV/AMF hardware trial on real GPU: NOT PROVEN. MSVC/vcpkg: NOT RUN |

| K2 Android external deps + OFL font pack | #86 | Pinned deps cross-built per ABI from DEPS_PIN tarballs (SHA-256 verified): libass/FreeType/FriBidi/HarfBuzz (drawtext/subtitles, no fontconfig), LAME MP3, Opus, OpenH264/Kvazaar/libvpx/SVT-AV1 software encoders, staged into jniLibs beside FFmpeg; bundled OFL font pack (Noto Sans/Gurmukhi/Devanagari Regular+Bold, Bebas Neue, licence texts in-app) installed to filesDir/fonts, planner emits drawtext fontfile= by fontId/script/bold. Local: font_pack_test 6/6, drawtext+subtitles burn-in with bundled Gurmukhi font on host FFmpeg (frame PNG 6893/5700 bytes vs 1501 blank). Android arm64 build + x86_64 emulator proof in android-ffmpeg CI; real device NOT RUN |

| K3 beauty UI wiring + landmark licence eval | #88 | Beauty tool opens panel: presets, 28 sliders by category, colour swatches, before/after hold+split, CPU-reference preview on synthetic fixture (labelled synthetic in UI); settings save per clip undoable in clip properties; export planner warns beauty saved-but-not-applied (no model bundled). Local: app flutter test 59/59 (47 baseline + 12 new beauty), analyze clean; beauty package 189/189 + 128/128. Licence eval docs/BEAUTY_MODEL_LICENCES.md: MediaPipe Face Landmarker recommended (Apache-2.0 code+weights, 478 pts), owner approval pending; dlib/InsightFace weights non-commercial, face-api.js/OpenCV LBF unclear — none bundled |
| K1 iOS bundled FFmpeg + Photos picker | (this PR) | LGPL FFmpeg device-arm64 + sim-arm64 CI-built, staged as dynamic frameworks/XCFrameworks (libav* + TongCutFFmpeg in-process fftools, licence + privacy manifests in app), gateway runs bundled FFmpeg in-process with h264_videotoolbox export, PHPicker/Files import (copy to app-private, no Photos read permission), Photos add-only export save; ios-ffmpeg CI: unsigned device packaging verified + simulator XCTest (generate/probe/frame/export/Photos save); real iPhone NOT RUN — docs/IOS_FFMPEG.md |


| L2 home drafts/templates/photo | merged | Real draft persistence (.tongcut files, atomic save, rename/duplicate/delete, corrupt drafts surfaced with parse error), debounced autosave + crash-recovery banner, templates screen over the K4 own starter pack (8 templates/12 filters bundled byte-identical, drift-checked by test; instantiates a real saved draft), photo editor entry wired to PhotoEditSession (crop/rotate/flip/filter/beauty strengths/text+sticker records, session JSON save/reload). Mobile drafts root fell back to temp and photo export was not wired at L2 — both superseded by M2 (below); photo beauty recorded not rendered. Local: flutter test 87/87 (22 new L2); analyze 1 pre-existing info in editor_controller (fixed by L1). Device persistence NOT RUN; detail docs/L2_HOME_DRAFTS.md |

| L3 beauty landmark adapter (fail-closed) | merged | MediaPipe Face Landmarker licence record (Apache-2.0 code+weights, 478 pts, SHA-256 pinned, not bundled), gate refusing inference until owner approval/bundling/hash/notices/platform floors, documented topology (image-left), strict 478->468 conversion + iris centres, provider over injected detector; synthetic 478 fixture -> CPU retouch/reshape/makeup proof. Local: beauty analyze clean, adapter 67/67, existing 189/189 + pipeline 128/128. Real model/face/device NOT RUN; blocker in docs/BEAUTY_MODEL_LICENCES.md |

| L1 editor tools UI (Audio/Text/Stickers/Effects/Captions) | merged | All five remaining editor tools wired to real undoable timeline state: audio bin add + selected-clip volume/fades + track mute/solo (export mix; preview has no audio playback yet, labelled in-sheet), text clips (font/bold/box/size/position/colour/duration, script-detected bundled OFL fonts), own word/symbol sticker catalogue drawn with bundled fonts (glyphs verified in TTF cmaps, no external assets), per-clip blur/denoise sliders on the shared render graph + timed effect-range clips composited in export via timeline-enabled gblur/nlmeans/colour-preset filters (preview lists the layer; shader frame does not apply range effects yet, labelled), manual captions (auto captions AI, skipped). Preview stage draws text/caption/sticker clips at the playhead at export position/size/font. Planner: media-less sticker drawtext, effect-track compositing (unknown effects warn per clip), base-clip audio fades. Local: flutter analyze clean, flutter test 78/78 (65 baseline + 13 new editor_tools incl. real-FFmpeg synthetic export with sticker+caption+range-effect, ffprobe-verified). Device runs NOT RUN |
| M2 mobile drafts + photo export | (this PR) | Mobile drafts in app-support via the native_media channel (Android filesDir/drafts, iOS Library/Application Support/drafts), no temp fallback on mobile (resolution failure = honest error + retry; DraftStore.defaultRoot throws on mobile); photo export renders the session to PNG (crop/rotate/flip/shared filter colour matrix/text overlays, temp+rename, 4096px cap) and publishes to gallery (Android Pictures/TongCut, iOS Photos image asset; desktop <drafts>/exports), beauty/sticker/gamma-hue warnings surfaced. Local: flutter analyze clean, flutter test 124/124 (18 new M2); Kotlin/XCTest additions CI-only. Real device NOT RUN; detail docs/M2_MOBILE_DRAFTS_PHOTO_EXPORT.md |

Main at J4 start: `be186918` (I1–I4 merged, PRs #77–#80).

## Proven (only this)

- Pure-Dart package logic per the tallies above, on local Linux
  host and/or CI as recorded per PR.
- Editor import→edit→preview→export end-to-end on Linux/desktop
  with **system** FFmpeg and synthetic media (I1), preview frame
  through the I2 GPU shader widget headless, same graph/hash as
  export. J1: overlay/text/audio tracks composite into export
  (see J1 row); L1 composites effect-range clips and media-less
  own stickers too — unknown effects and content-less stickers
  still warn, never silently drop.
- Shader colour math vs FFmpeg on CPU reference (I2 numbers above);
  shader compiles/paints headless in widget tests.
- Linux x86_64 LGPL FFmpeg build + H.264/VP9/AV1 synthetic export
  proof (I3). CI build evidence: Linux, Android debug APK,
  Windows, macOS, iOS `--no-codesign` (unsigned; build only).
- Beauty pipeline math on a synthetic 468-point fixture face +
  seeded portrait (I4, 128 checks). No real face, no model.
- Beauty editor UI wiring (K3): panel/sliders/presets/before-after
  drive the CPU reference on the synthetic fixture; per-clip
  settings save/undo/round-trip; export warns beauty not applied.
  Synthetic only — no real-frame beauty proof.
- Editor tools UI (L1, merged): Audio/Text/Stickers/Effects/
  Captions sheets write undoable timeline clips/properties that
  preview layers and the export planner consume (78/78 app tests
  incl. real-FFmpeg synthetic sticker+caption+range-effect
  export). Preview audio playback and shader range effects are
  not implemented and are labelled as such in the UI.
- Device smoke harness mechanics (J4): synthetic media generation
  and checklist record/validate/summarize, self-tested in CI.

## NOT RUN / not claimed

1. **Any real-device run, on any platform** — install, launch,
   import→edit→export, beauty, performance: all NOT RUN
   (docs/DEVICE_MATRIX.md). Fill it only via docs/DEVICE_SMOKE.md.
2. Android app import/export on a real device (J2 bundles FFmpeg +
   picker + MediaStore publish, emulator-proven in CI; physical
   device NOT RUN). iOS: K1 bundles FFmpeg in-process +
   PHPicker/Files import + Photos save, simulator-proven in CI;
   real iPhone/iPad NOT RUN, picker UI not automated.
3. Real GPU/device preview frame vs export parity; decoder-texture
   frame source. Headless compile ≠ device GPU proof.
4. Native FFmpeg device proof: Android arm64 bundled in-app (J2,
   emulator x86_64 proof), iOS device-arm64 bundled in-app (K1,
   simulator execution proof, unsigned device packaging only),
   macOS not bundled into the app yet; H.265 software path (Kvazaar) and
   hardware encode on devices NOT PROVEN; external deps not all
   version-pinned (`native/ffmpeg/DEPS_PIN.txt` TODO rows).
5. Beauty: real landmark model not bundled (K3 recommends
   MediaPipe Face Landmarker, Apache-2.0 code+weights; L3 landed
   the fail-closed adapter + synthetic proof, owner approval to
   bundle still pending — docs/BEAUTY_MODEL_LICENCES.md), beauty not
   applied to real clips or export yet (UI preview is a labelled
   synthetic CPU reference; export warns), GPU shader compile/run,
   real-time fps, preview=export beauty parity.
6. Screen-reader traversal (TalkBack/VoiceOver/Narrator/Orca),
   large-text and touch-target behaviour on devices — checklist
   only (docs/SCREEN_READER_TRAVERSAL.md, docs/ACCESSIBILITY.md).
7. Signed production builds, notarization, store submission
   (configs/drafts only; owner accounts ready, secrets never in repo).
8. Asset packs (own stickers/fonts/music/LUTs) with licence
   records; bundled Noto Sans Gurmukhi; native-speaker l10n review.
9. Performance gates: preview fps, 1080p/4K export time, peak
   memory, low-end proxy smoothness — unmeasured everywhere.

Slice issues stay open until their device/CI gate is proven, even
where model+tests merged.

