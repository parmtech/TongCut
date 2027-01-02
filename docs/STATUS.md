# TongCut status — 2027-01-02 (slices A-G landed, main `1d33eed1`; recount below)

Blueprint: docs/BLUEPRINT.md (19 slices S0–S18, then integration
I1–I4, then blueprint-tally slices 1-17 of 2026-12-28). Own
code/assets, CapCut-inspired UX only. AI skipped, hooks ready.
This refresh describes main `f1e00cde` plus slices 10-16 as
staged/in-CI above; it is a statement about GitHub main only
once each of those slices has merged CI-green on its exact
head (coordinator updates the head reference then). This file is the truth record: **proven** means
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

| J1 compositing + LGPL filters | #84 | Export planner composites overlay/additional-video (`overlay`), text/caption (`drawtext`), sticker-with-media, audio + overlay audio (`adelay`+`amix`, mute/solo); preview lists same layers at playhead. GPL `eq`/`boxblur`/`hqdn3d` replaced: `colorbalance`/`curves`/`hue`, `gblur` (BlurNode), `nlmeans` (DenoiseNode); shader/CPU math updated (blur/denoise shader-unsupported). Local tallies: render 68/68 (214 assertions), colour 60/60 (469), app flutter 42/42 on locally rebuilt LGPL FFmpeg 9.1 (synthetic compositing export ffprobe+pixel+RMS verified); shader parity colour-only meanAbs 1.004/255, full 6.583/255 |

| J3 Windows build + deps pin + H.265 | #82 | Windows real MSYS2 UCRT64 FFmpeg 9.1 LGPL build in CI: MF/D3D11VA + NVENC/QSV/AMF compiled in, licence gate pass, software encoders (libopenh264/libkvazaar/libvpx-vp9/libsvtav1) trial-required and probe passed on windows-latest; DEPS_PIN.txt 17 deps pinned version+URL+SHA-256, zero TODO, check-deps-pin gates CI; kvazaar 2.3.1 H.265 software fallback default on Windows+Linux (local eval 640x360 30f in 0.74s ~41fps; Linux CI H.265 synthetic export required). MF/NVENC/QSV/AMF hardware trial on real GPU: NOT PROVEN. MSVC/vcpkg: NOT RUN |

| K2 Android external deps + OFL font pack | #86 | Pinned deps cross-built per ABI from DEPS_PIN tarballs (SHA-256 verified): libass/FreeType/FriBidi/HarfBuzz (drawtext/subtitles, no fontconfig), LAME MP3, Opus, OpenH264/Kvazaar/libvpx/SVT-AV1 software encoders, staged into jniLibs beside FFmpeg; bundled OFL font pack (Noto Sans/Gurmukhi/Devanagari Regular+Bold, Bebas Neue, licence texts in-app) installed to filesDir/fonts, planner emits drawtext fontfile= by fontId/script/bold. Local: font_pack_test 6/6, drawtext+subtitles burn-in with bundled Gurmukhi font on host FFmpeg (frame PNG 6893/5700 bytes vs 1501 blank). Android arm64 build + x86_64 emulator proof in android-ffmpeg CI; real device NOT RUN |

| K4 own starter pack + proxy | #85 | 64 own/generated starter assets (8 templates, 12 transitions, 12 filters, 24 stickers, 4 music loops, 4 LUTs; 801,622 bytes) with per-asset licence manifest (SHA-256, MIT, no UNKNOWN), tongcut_assets package (manifest validation, presets, proxy policy/args with GPL encoders refused, preview=proxy/export=original guard), synthetic 4K proxy proof on local host (960x540 proxy, 1/16 pixels, 36.95 fps generation — host measurement, not a device claim); package 38/38 tests, 956 assertions; detail docs/K4_ASSETS_PROXY.md |
| K3 beauty UI wiring + landmark licence eval | #88 | Beauty tool opens panel: presets, 28 sliders by category, colour swatches, before/after hold+split, CPU-reference preview on synthetic fixture (labelled synthetic in UI); settings save per clip undoable in clip properties; export planner warns beauty saved-but-not-applied (no model bundled). Local: app flutter test 59/59 (47 baseline + 12 new beauty), analyze clean; beauty package 189/189 + 128/128. Licence eval docs/BEAUTY_MODEL_LICENCES.md: MediaPipe Face Landmarker recommended (Apache-2.0 code+weights, 478 pts), owner approval pending; dlib/InsightFace weights non-commercial, face-api.js/OpenCV LBF unclear — none bundled |
| K1 iOS bundled FFmpeg + Photos picker | #87 | LGPL FFmpeg device-arm64 + sim-arm64 CI-built, staged as dynamic frameworks/XCFrameworks (libav* + TongCutFFmpeg in-process fftools, licence + privacy manifests in app), gateway runs bundled FFmpeg in-process with h264_videotoolbox export, PHPicker/Files import (copy to app-private, no Photos read permission), Photos add-only export save; ios-ffmpeg CI: unsigned device packaging verified + simulator XCTest (generate/probe/frame/export/Photos save); real iPhone NOT RUN — docs/IOS_FFMPEG.md |


| L2 home drafts/templates/photo | #91 | Real draft persistence (.tongcut files, atomic save, rename/duplicate/delete, corrupt drafts surfaced with parse error), debounced autosave + crash-recovery banner, templates screen over the K4 own starter pack (8 templates/12 filters bundled byte-identical, drift-checked by test; instantiates a real saved draft), photo editor entry wired to PhotoEditSession (crop/rotate/flip/filter/beauty strengths/text+sticker records, session JSON save/reload). Mobile drafts root fell back to temp and photo export was not wired at L2 — both superseded by M2 (below); photo beauty recorded not rendered. Local: flutter test 87/87 (22 new L2); analyze 1 pre-existing info in editor_controller (fixed by L1). Device persistence NOT RUN; detail docs/L2_HOME_DRAFTS.md |

| L3 beauty landmark adapter (fail-closed) | #89 | MediaPipe Face Landmarker licence record (Apache-2.0 code+weights, 478 pts, SHA-256 pinned, not bundled), gate refusing inference until owner approval/bundling/hash/notices/platform floors, documented topology (image-left), strict 478->468 conversion + iris centres, provider over injected detector; synthetic 478 fixture -> CPU retouch/reshape/makeup proof. Local: beauty analyze clean, adapter 67/67, existing 189/189 + pipeline 128/128. Real model/face/device NOT RUN; blocker in docs/BEAUTY_MODEL_LICENCES.md |

| L1 editor tools UI (Audio/Text/Stickers/Effects/Captions) | #90 | All five remaining editor tools wired to real undoable timeline state: audio bin add + selected-clip volume/fades + track mute/solo (export mix; preview audio since wired by M1 (#92)), text clips (font/bold/box/size/position/colour/duration, script-detected bundled OFL fonts), own word/symbol sticker catalogue drawn with bundled fonts (glyphs verified in TTF cmaps, no external assets), per-clip blur/denoise sliders on the shared render graph + timed effect-range clips composited in export via timeline-enabled gblur/nlmeans/colour-preset filters (preview lists the layer; shader frame does not apply range effects yet, labelled), manual captions (auto captions AI, skipped). Preview stage draws text/caption/sticker clips at the playhead at export position/size/font. Planner: media-less sticker drawtext, effect-track compositing (unknown effects warn per clip), base-clip audio fades. Local: flutter analyze clean, flutter test 78/78 (65 baseline + 13 new editor_tools incl. real-FFmpeg synthetic export with sticker+caption+range-effect, ffprobe-verified). Device runs NOT RUN |
| M1 preview audio | #92 | Play renders the audible mix from the playhead with the export FFmpeg rules (mute/solo/hidden, clip volume + volume keyframes, fades, trim/speed/reverse, delay + amix normalize=0) and plays it synced to the playhead; pause/seek/edit stop and re-render. Local: flutter analyze clean, flutter test 117/117 (11 new preview_audio incl. real-FFmpeg mix RMS: half-volume ratio 0.5, muted silent). Native players (Android MediaPlayer, iOS/macOS AVAudioPlayer) compile-checked by CI only; device playback NOT RUN — docs/PREVIEW_AUDIO.md |
| M2 mobile drafts + photo export | #94 | Mobile drafts in app-support via the native_media channel (Android filesDir/drafts, iOS Library/Application Support/drafts), no temp fallback on mobile (resolution failure = honest error + retry; DraftStore.defaultRoot throws on mobile); photo export renders the session to PNG (crop/rotate/flip/shared filter colour matrix/text overlays, temp+rename, 4096px cap) and publishes to gallery (Android Pictures/TongCut, iOS Photos image asset; desktop <drafts>/exports), beauty/sticker/gamma-hue warnings surfaced. Local on the M2 branch: flutter analyze clean, flutter test 124/124 (18 new M2); Kotlin/XCTest additions CI-only. Hand-merged onto main `7148c22e` at head `46ac4a8d`: CI 12/12 success on that exact head, local flutter 135 pass / 0 fail / 15 skip (the 15 opt-in design-screenshot captures skipped without their env var); merged as main `55974f38`. Real device NOT RUN; detail docs/M2_MOBILE_DRAFTS_PHOTO_EXPORT.md |
| M3 design screenshots from code + STATUS refresh | #93 | Opt-in capture harness `apps/tongcut/test/design_screenshots_test.dart` (skipped unless `TONGCUT_SCREENSHOT_DIR` is set, so CI never pixel-compares across hosts): 15 headless renders of the real screens — home/editor/templates/beauty at phone 390x844 and desktop 1440x900, Filters/Audio/Text/Stickers/Effects/Captions tool sheets at phone, Text sheet at desktop. Editor shot is the honest empty state; tool/beauty sheets sit over a synthetic selected clip; beauty preview is the panel's labelled synthetic CPU face; templates are the real bundled K4 pack; home shows an empty draft store. Harness loads the app's declared fonts and points theme text at bundled Noto Sans (platform font unavailable headless). Local: capture run 15/15, `flutter analyze` clean, full `flutter test` 106 pass / 0 fail / 15 skip (the 15 screenshot captures skipped without the env var). Headless renders are not device screenshots and prove no device behaviour. Observed in the renders, not fixed here: selected-chip labels are light-grey on Matte Lemon (low contrast), and template cards wrap the `9:16` canvas label at phone width |

| N1 truth docs | #95 | STATUS/FEATURE_MATRIX/RELEASE_CHECKLIST/DEVICE_MATRIX rewritten to main `55974f38` truth (~44% then); docs only |
| N2 desktop bundled FFmpeg | #96 | Pinned LGPL FFmpeg 9.1 staged inside Linux/Windows/macOS app bundles (transitive deps, rpath/@loader_path, licence notices, SHA-256 manifest), resolver prefers bundled pair, `TONGCUT_REQUIRE_BUNDLED_FFMPEG=true` fails build closed, CI verifies in-bundle binaries (clean env, synthetic encode, ffprobe). macOS bundle native+VideoToolbox only (no libopenh264/kvazaar/vpx/SVT-AV1/Opus/MP3/libass yet); Windows/Linux hardware encode NOT PROVEN; no real desktop/clean-machine GUI run — docs/DESKTOP_FFMPEG.md |
| N4a colour grade wiring | #97 | `tongcut_colour` now an app dependency: Filters Presets/Adjust (12 sliders)/HSL (6-band)/Curves (master+R/G/B)/LUT (bundled own + `.cube` import validated) sheet, grade in shared render graph + export (`huesaturation`/`curves`/`lut3d`), CPU-reference still preview for advanced parts (labelled, approximations documented). Local: render 78/78 (252 assertions), colour 60/60 (469), app flutter 143 pass / 0 fail / 19 skip (screenshot captures). Colour wheels/adjustment layers not wired; device GPU parity NOT RUN |
| N5a export breadth + release staging | #98 | Export dialog: MP4·H.264/H.265, MOV·H.264/H.265, WebM·VP9, MP4·AV1, GIF, MP3/WAV audio-only; 720p/1080p/2K/4K, fps 24/25/30/50/60, MP3 bitrate, size estimate, live encoder-probe capability verdict (refused preset disables Export with reason). Planner plans every container (audio-only sinks video, GIF palette two-pass). `release-builds.yml` desktop jobs stage+verify bundled FFmpeg fail-closed; artefacts UNSIGNED, workflow dispatch-only and NOT RUN as a release build. Local: app flutter 159/0/20 skip, synthetic export per format ffprobe-verified, export package 77/77 (559 assertions), release validator 632/0. Batch/background/cover export unbuilt; iOS release job does not stage iOS FFmpeg frameworks yet |
| N4c captions + l10n wiring | #99 | `tongcut_text` + `tongcut_l10n` now app dependencies: SRT import (path/picker/paste, malformed/overlap/clash rejected with line named, one undoable command) + canonical SRT export (round-trips byte-for-byte), 7 caption style presets compiled to drawtext + preview anchors, EN/PA/HI language switcher in a real Settings sheet (persisted, script-aware first-launch, bundled Noto Gurmukhi/Devanagari rendering). Local: app flutter 167/0/21 skip, text 32/32 (208), l10n 110/110. Labels without catalog keys stay English; native-speaker review NOT RUN; WebVTT import not wired (SRT is the wired format); auto captions AI, skipped |
| N4b motion wiring | #100 | `tongcut_motion` now app+render dependency: Edit Keyframes (position/scale/rotation/opacity, graph, easings, add-at-playhead, undoable) / Speed (presets + constant + 5-point custom curve, ripple, exact-integral `setpts` retime, audio at average speed labelled) / Transitions (only xfade-equivalent presets offered; `xfade`/`acrossfade` export, preview blend) sheet, `MotionTransformNode` in shared graph. Local: motion 55/55 (1844 assertions), render 88/88 (303), app flutter 160/0/22 skip incl. real-FFmpeg synthetic keyframe+speed+transition export. Scale-only keyframe export bug (found by N6) fixed: animated scale always pads onto a fixed canvas (`pad=...:eval=frame`) in compiler + overlay planner, corner-pixel proof in e2e harness |
| N4e audio depth | #101 | Audio sheet: 3-band EQ, `afftdn` noise reduction, voice presets (Deep/Chipmunk/Echo/Hall/Robot/Telephone), voice/music ducking (`sidechaincompress`, no-trigger warns), fade curves + crossfade-into-next, voiceover recording (Android MediaRecorder / iOS+macOS AVAudioRecorder native code, Linux/Windows honest refusal). One compiler (`audio_fx.dart`) for preview mix + export, parity asserted string-for-string. Local: app flutter 193/0/26 skip incl. synthetic ducking/EQ/denoise/pitch measurements + ffprobe-verified export. Real microphone capture NOT RUN on any device (native recorder CI-compile only); loudness/waveform/beat/extract not wired |
| N6 e2e proof harness | #102 | Host proof in flutter-ci analyze-test (`TONGCUT_E2E_REQUIRE=1`, fails instead of skipping): synthetic import→split/trim→colour grade→position keyframes→text→manual caption→audio volume/fade→preview (graph hash = export graph hash)→720p export with ffprobe + pixel + audio (Goertzel/RMS) asserts. Same edit sequence in the real app binary on Android x86_64 emulator (bundled FFmpeg + `h264_mediacodec`, ffprobe asserts); Linux bundle headless launch smoke under Xvfb. Local: e2e 1/1, full app 185/0/25 skip (distro FFmpeg). Emulator/Xvfb are CI-runner evidence, not device evidence; iOS simulator/macOS/Windows app-binary e2e NOT RUN — docs/E2E_PROOF.md |
| N4d masks/chroma/blend/PiP/stabilize | #104 | Effects sheet per-clip undoable masks (circle/rect/linear, feather), chroma key, blend modes, PiP transform, stabilization (`deshake`), optical-flow slow-mo (`minterpolate`); `tongcut_track` now wired; export planner composites all into the filtergraph, preview layers list same state. (PR #103 was closed unmerged, superseded by this hand-merge onto main `ccbaf340`.) Local: track_effects 13/13 incl. real-FFmpeg pixel exports (chroma+mask+PiP, blend multiply, deshake+optical-flow), track package 27/27 (299 assertions); full app suite locally OOM-killed, not claimed — CI on exact head was the gate. Real-footage stabilization quality / GPU preview parity NOT RUN |
| Chip contrast fix | #105 | Selected-chip label dark on Matte Lemon (`secondaryLabelStyle` + checkmark) globally; regression test. Local: analyze clean, widget_test 14/14. Fixes the M3-observed low-contrast selected chips |
| Decoder-texture preview frame source | #106 | Dart frame-source abstraction + selection (`lib/preview/frame_source.dart`): Android decoder texture (MediaPlayer/MediaCodec → SurfaceProducer, `DecoderTextureBridge.kt`) used **only** for visually-identity graphs, because Flutter fragment shaders cannot sample an external texture — effected graphs fall back to the FFmpeg-still shader path with the reason labelled in the editor stage, never the raw clip; decoder failure falls back with reason; transition windows take the still path. iOS/macOS AVPlayerItemVideoOutput/Metal and desktop decoder texture NOT implemented (honest labelled fallback). Local: analyze clean, frame_source+gpu_preview 23/0/0; full local flutter 223 pass / 27 skip / 1 fail was OOM-killed (the 1 e2e failure reran 1/1 alone), not claimed as a clean full pass. Merged main `730044cb`; CI 13/13 success on exact head `76ca0ece` (analyze-test via `flutter test --concurrency=1`; iOS job succeeded on rerun attempt 4 after queue cancellations). Android native side is compile/CI evidence only — real-device decoder-texture playback/seek/rotation NOT RUN; detail docs/DECODER_TEXTURE_PREVIEW.md |
| Scale-only keyframe export fix | #108 | Scale-only keyframes now shrink the exported picture (fixed-canvas pad in compiler + overlay planner) with pixel proof; the known-bug notes in FEATURE_MATRIX/RELEASE_CHECKLIST at the 58% recount are superseded. Device run NOT RUN |
| iOS release FFmpeg staging + macOS pinned deps | #109 | `release-builds.yml` iOS job now stages the bundled FFmpeg XCFrameworks exactly like the `ios-ffmpeg.yml` CI proof job (fetch-verify, device-arm64 + sim-arm64 LGPL build, `stage-ios.sh`, licence gate), builds the IPA with `TONGCUT_REQUIRE_BUNDLED_FFMPEG=1` (embed phase fails closed without frameworks) and verifies all 8 frameworks + privacy manifests + licence notices inside the IPA before upload — previously the release IPA would have shipped UI-only. macOS: new `native/ffmpeg/scripts/build-deps-macos.sh` builds the pinned external deps from `DEPS_PIN.txt` (SHA-256 verified: freetype/fribidi/harfbuzz/libass, lame, opus, openh264, kvazaar, libvpx, SVT-AV1, dav1d, webp; system zlib) for the host arch, `build-macos.sh` defaults to the full dep set + VideoToolbox when `TC_DEPS_PREFIX` is set (native+VideoToolbox-only remains the ffmpeg-ci proof build and must not ship), and both `flutter-ci.yml` and the release macOS job build/stage/verify with it (`libopenh264` + `h264_videotoolbox` in-bundle encodes). Release-config validator extended with static gates for both (660 passed / 0 failed locally on the full scan tree). `release-builds.yml` is still dispatch-only and has NOT RUN as a release build; signing/submission remain owner-gated; universal arm64+x86_64 macOS bundle, clean-machine run and real-device runs NOT RUN |

| Real Settings screen | #110 | Full Settings screen replaces language-only sheet: EN/PA/HI language, export defaults (format+tier preselected in export dialog, initial path extension follows), proxy-editing toggle (preview proxy scale half/full, export always original), autosave toggle (gates debounced snapshots, explicit save on exit always), storage sizes + confirmed cache clear (cache artefacts only, never drafts/imports/exports/settings), large-text respect toggle (default follows OS scale), privacy (offline/no upload), about/version (test-asserted vs pubspec) + licence notices (MIT/LGPL/OFL/BSD). Persisted merged with languageTag in one tongcut-settings.json (neither writer erases the other; corrupt values fall back per field). Local: flutter analyze clean; settings 12/12; settings+captions+export-presets+widget+home/templates 61 pass / 0 fail / 1 skip; phone+desktop screenshots from actual code. Generated proxy files in-app were not done at #110 (superseded by the proxy slice below); device persistence/large-text/screen-reader NOT RUN — docs/SETTINGS.md |
| Generated proxy files | #111 | Settings proxy toggle now generates real proxy files in-app for large/4K sources (long side >1920, >60 fps, or >50 Mbit/s) via the bundled-FFmpeg gateway into `<drafts-parent>/cache/proxies` (hash-keyed sampled-content SHA-256, sidecar + ffprobe-validated reuse, corrupt cache regenerated, `.part`→rename only after validation, progress/cancel in editor status bar, GPL encoders never selected); preview frame/transition/decoder-texture read the ready proxy, export always original with a fail-closed guard, Settings cache clear covers proxies (+ temp fallback). Local: proxy_media_test 8/8 (synthetic 2560x1440 real-FFmpeg → 1280x720 proxy ffprobe-verified; cancel/fail/guard/cache-clear/controller/settings-text). On-device generation + low-end smoothness NOT RUN — docs/PROXY.md |
| Own asset pack expansion | #112 | Pack 1.1.0: 64 → 148 own/generated assets (+12 templates wedding/Punjabi/business/reel, +12 filters, +12 transitions, +36 stickers (12 SVG shapes + 24 glyph-verified word stickers), +12 text styles; original 64 files byte-unchanged, expansion licence records in manifest, generator `--check` PASS 148, totalBytes=829697). 144 bundled byte-identical (music canonical-only) and drift-tested; templates category filter, pack filters via shared grade (`packFilterId`), pack transitions via allowlisted `xfadeOverride` (export exact, preview generic blend labelled), word stickers + text styles in tool sheets. Exact test tallies in the PR from CI on the exact head; device rendering/export of new presets NOT RUN — docs/ASSET_PACK.md |
| SVG shape-sticker rendering | #113 | All 36 own SVG shapes render via one in-app parser/painter (no third-party SVG lib/assets, external refs fail closed): Stickers-sheet thumbnails, editor preview overlay at export geometry, photo preview; video export rasterises in-app to transparent PNG + FFmpeg `overlay` (missing PNG warns, parse failure refuses export), photo PNG export draws at recorded bounds and refuses unknown ids. Local: analyze clean, svg_sticker 6/6 incl. all-36 raster pixel proof + real-FFmpeg frame pixel proof + photo pixel proof; full-suite/CI tallies in PR. Screenshots from code: templates-wedding phone+desktop, stickers (shapes), filters (pack) captured headlessly. Real-device rendering/export NOT RUN — docs/ASSET_PACK.md |
| Music browser/bundling + save-own-template | #114 | 4 own generated loops (MIT licence records in pack manifest) bundled byte-identical (148/148 pack assets now bundled, drift-tested); Audio sheet Own music library: manifest-validated catalogue, preview play/stop via preview-audio player, install verifies SHA-256+WAV header fail-closed, Add places music-role clip at playhead (undoable, preview mix + export). Save current project/draft as own template (sanitised snapshot: user media → placeholder slots, no device paths, bundled music kept as bundle reference), Templates → Your templates list/use (fresh draft, loops re-installed)/export shareable `.tongcut-template.json`/import (smuggled-path refusal)/delete. Exact tallies in PR from CI on exact head; screenshots from code (audio music phone, your-templates phone+desktop); device playback/share sheet NOT RUN — docs/MUSIC_TEMPLATES.md |
| Template canvas label wrap fix | #115 | `9:16` canvas label stays on one line on template cards (M3-observed wrap); cosmetic, no feature claim |
| Native share sheet + music auto-loop/beat trim | #116 | Share completed export file + template file: Android ACTION_SEND chooser via FileProvider (androidx.core 1.13.1 pinned), iOS UIActivityViewController (iPad popover), macOS NSSharingServicePicker; Windows/Linux honest folder+clipboard fallback stated in result (no native sheet wired there). Music: Audio-sheet loop-to-timeline-end (default on) + beat-grid trim toggles, selected-clip BPM/loop/beat-trim; repeats are real clips (preview=export), grid from recorded/set BPM, no beat detection. Exact tallies in PR from CI on exact head; screenshots from code (audio music + loop controls, your-templates Share, editor, phone); real-device share sheet/destinations NOT RUN — docs/SHARE_MUSIC_LOOP.md |
| Canvas depth | #118 | Canvas sheet: ratio incl. original/custom, crop insets, quarter+fine rotate, flip, zoom/pan, background colour/blur-fill/image (missing image refuses export), frame border solid/double — undoable model with pre-slice JSON defaults, canvas stage in the shared preview/export render graph (shader/CPU geometry for colour backgrounds; blur/image and canvas+motion preview as labelled FFmpeg graph still; decoder texture disabled for non-plain canvas). Local: core 75/75 (406 assertions), render 98/98 (344), app depth_canvas 10/10 incl. real-FFmpeg quadrant pixel checks, gpu_preview 6/6, frame_source 17/17, widget 14/14, compositing 4/4, motion 9/9; analyze clean; canvas sheet screenshots from code phone+desktop. Device NOT RUN — docs/CANVAS.md |
| Timeline completeness | #121 | Ripple delete/trim, duplicate (ripple insert), replace media keeping timing/effects (wrong-kind/too-short/missing-media refused honestly), freeze frame at playhead (loop-held frame, silent audio), reverse (`reverse`/`areverse` in the one preview=export graph; labelled still preview at the exact reversed instant; variable-curve+reverse refused), markers add/name/jump/delete (chips + ruler ticks) — timeline toolbar + Clip sheet, every op one undoable command; reversed split/trim source windows and preview-audio reversed-seek segment fixed; `loop` filter added to pinned LGPL allowlist with configure asserts (reverse/areverse already enabled, now asserted). Local: core 84/84 (469 assertions, was 75/406), render 101/101 (356, was 98/344), app timeline_completeness 8/8 incl. real-FFmpeg reversed+frozen export (blue→red order, held green, 5.0s duration, freeze segment silent RMS), timeline 12/12, compositing 4/4, preview_audio 11/11, frame_source 17/17, editor_tools 13/13, motion_wiring 9/9, widget 14/14, e2e_flow 5/5; analyze clean; editor timeline + clip sheet phone screenshots from code (synthetic clips labelled). Device/bundled-FFmpeg-rebuild/screen-reader NOT RUN — docs/TIMELINE_COMPLETENESS.md |
| Shader-preview parity | #122 | GPU shader now carries per-clip blur (13x13 Gaussian taps), base-clip mask shapes (SDF alpha, canvas coordinates) + chroma key without despill, range-effect blur/preset, and grade vignette (YUV cos^4 model) + sharpen (luma unsharp) when they are the grade's only advanced parts; denoise, chroma despill, grade grain and canvas blur/image backgrounds preview as a labelled FFmpeg graph still (identical export graph + mask/chroma/range post chain), advanced grades stay on labelled CPU still, decoder texture disabled while mask/chroma/range active. Measured CPU-reference (= shader math) vs FFmpeg on synthetic 320x240 frame, tolerance mean abs diff ≤4.0/255: blur σ2 2.325 / σ6 3.908, mask circle 1.252 / rect 1.506 / linear 1.142, chroma 1.504, vignette50 1.769, sharpen50 1.639, range blur σ4 0.570, range preset 0.752 (maxima 4–112, edge/YUV420-dominated); despill model 2.785 mean / 108 max and grain model 17.354 mean stay on graph still. iOS/macOS/desktop decoder-texture feasibility audited: native plugin + compositor required, no Dart route, labelled fallback kept. Local: render 109/109 (406 assertions, was 101/356), app gpu_preview 8/8 + preview_parity 5/5, parity tool PASS, editor effects-preview phone screenshot from code (synthetic green-screen sample, headless). Device GPU/decoder/fps NOT RUN — docs/PREVIEW_PARITY.md. Credited in the then ~64% recount (superseded by slice-17 recount below) |
| Preview parity I (shader depth) | slice 9 | Live shader grade: HSL/curves/wheels/LUT + adjustment layers baked into 33³ lattice textures (pre/post groups, multi-LUT, missing LUT/background refuses), grain at measured amplitude (pattern differs, labelled), green despill fitted (blue/expand graph still), 7×7 bilateral denoise labelled approximation, canvas blur/image backgrounds in shader, whole-frame Impeller pass grades range/adjustment over overlay/text (base-only labelled where unsupported), shaped xfade transition geometry (dissolve/pixelize opacity, labelled). Parity tool PASS 2026-12-29 (synthetic 320×240, tolerance mean ≤4.0/255): green despill 1.223, LUT grade 1.553, denoise s6/s10/s20 3.373/2.845/3.894, canvas blur 1.867, whole-frame adjustment 1.145; grain pattern diff 15.565 and extreme-HSL grade 24.294 measured, not budgeted. Device GPU/Impeller NOT RUN — docs/PREVIEW_PARITY.md |
| Slice A partial-close (5.4/7.2/7.3/2.7/1.9) | staged, no PR | Exact green/blue despill+expand shader formulas (export-chain synthetic 1.223/1.182/1.119/1.097/255); exact huesaturation HSL model (extreme six-band 1.575/255 budgeted; combined-grade ~25/255 proven non-HSL by breakdown); grain amplitude corrected 2x (std delta 0.158/255 budgeted, pattern differs); denoise bilateral refit 9x9 (s6/s10/s20 2.097/2.222/2.979, noisier frame over tolerance, labelled); measured xfade alpha-mask transition preview all primitives (dissolve hash exact, fadeblack/white coefficients, squeezeh fixed; parity tool PASS budget 20/255); LRU preview still cache (effected still-based, native compositor still seam only). Parity tools PASS 2027-01-01. Device GPU/real footage NOT RUN — docs/PREVIEW_PARITY.md |
| Slice F preview parity (7.3/7.2/2.7/1.9) | staged, no PR | Combined grade ~25/255 closed to 2.505 budgeted (FFmpeg >1 headroom between exposure/temperature, colorbalance highlight weights plateau to white, pl=1 grey-collapse modelled; 49^3 lattice); grain YUV-plane model (per-channel std delta 0.369); denoise 13x13 refit (1.954/2.114/2.415); transitions distance/slice exact alpha (0.000), fade table, radial/pixelize/hblur/zoomin refits (diag worst 6.286); polygon/brush masks baked-alpha shader sampler (parity 1.011/1.020). Parity tools PASS. Device GPU NOT RUN — docs/PREVIEW_PARITY.md |
| Animated stickers (slice 12) | (this PR) | Own declarative keyframed format `tongcut-animated-sticker` v1 (vector shapes/text glyphs, easing, loop/ping-pong/once, no code/external refs, parser fails closed), 14 own starter stickers in pack 1.3.0 (186 assets, licence-recorded, bundled byte-identical, generator --check PASS 186), live Stickers-sheet previews + duration/loop controls (undoable add + loop change), editor preview paints shared frame-at-time math at the playhead, export rasterises one transparent PNG per export frame from the same math + FFmpeg overlay (cover included; missing/corrupt asset or sequence refuses export, never silent static). Local: app animated_sticker 9/9 incl. real-FFmpeg pixel proof (centroid movement), analyze clean. Device NOT RUN — docs/ANIMATED_STICKERS.md. Percentage not re-credited in this slice |
| Library content depth + downloadable packs (slice 16) | (this PR) | Pack 1.4.0: 186 -> 326 own/generated assets (music 4->16 with mood/beat metadata, SFX 24->48, filters 24->48, transitions 24->40, stickers 74->98, text styles 12->24, LUTs 4->12, templates 20->40 worldwide categories; previous 186 byte-unchanged, licence-recorded, bundled byte-identical, generator --check PASS 326). Downloadable packs = user-picked local `.tongcut-pack.json` import in Settings (no store/server/account invented): fail-closed validation (hash/licence/kind/path/oversize/code keys/content parsers), version conflict/downgrade refused, atomic upgrade, persisted installed packs merged into every catalogue, uninstall. 10,000+ templates remains owner-later backlog, not claimed. Device NOT RUN — docs/ASSET_PACK.md. Percentage not re-credited in this slice |
| l10n + accessibility code (slice 13) | (this PR) | Full UI catalog in tongcut_l10n: 1,529 English source templates each with Punjabi (Gurmukhi) + Hindi (Devanagari), on top of the 82-key catalog; every Text/label/tooltip/hint/semantics literal in the app resolves via context.t, controller status/warnings localise at display by template match, built-in preset/track/asset names via tKnown, missing entry = honest ⟦?⟧ marker (never silent English), source-coverage scan test (context.t literals, hard-coded literals, _setStatus templates). Accessibility code: localised icon-button tooltips/semantics, heading semantics, slider semantic formatters, 48dp targets (theme padded + swatches + timeline rows), textMuted contrast fixed to AA on all carbon surfaces (Matte Lemon on carbon only, selected-chip dark label kept), large-text 2x home/editor/settings widget tests (overflow fixes: preview empty state, timeline header, tool strip), keyboard focus traversal test. Local: l10n package 118/118, app l10n_a11y 16/16, captions_l10n+settings+widget 42/42, editor_tools+home_templates_photo+beauty_ui+timeline+desktop_input 64/64, flutter analyze clean. Native-speaker review NOT RUN; device screen-reader traversal NOT RUN — docs/ACCESSIBILITY.md. Percentage not re-credited in this slice |
| Project/media depth (slice 11) | (this PR) | Media link-vs-copy choice at import (per-import dialog + remembered Settings default; picker imports always copies, labelled; copy into app media library beside drafts, originalUri recorded), identity recorded per asset (size/mtime/SHA-256 full or sampled, additive schema-v1 fields, old projects load unchanged), bin rebuilt on draft open, missing (linked+copied) and changed-on-disk media listed in banner/status with export refused naming every file, relink one (probe/kind/duration validation, mismatch warnings need confirmation, undoable), relink-all from folder (hash > name+size > unique name, ambiguous never guessed), accept-changed identity refresh. Declarative effect plugin API v1.0 (core registry/negotiation, typed params, allowlisted graph ops only, no dynamic code loading; missing/incompatible plugin labelled in preview and export refuses by name) with own sample plugin app.tongcut.sample (Lemon glow + Soft vignette) wired preview=export on base/overlay/range. Local: core 96/96 (545 assertions), app media_depth_plugin 14/14, flutter analyze clean. Real-device picker/relink NOT RUN — docs/PROJECT_MEDIA_DEPTH.md, docs/EFFECT_PLUGIN_API.md |

| Audio depth 2: waveform/loudness/extract + WebVTT | #123 | Timeline waveform peaks from real FFmpeg PCM decode (50 buckets/s min/max, sampled-content-hash disk cache, generating/unavailable labelled, trim/reverse sliced); loudness normalisation per clip + project (loudnorm analysis pass -> exact measured gain, true-peak capped, identical `volume=<gain>dB` in preview mix + export, unmeasured target warns and applies nothing); extract video-clip audio to audio track (original muted, props inherited, undoable) or WAV file; WebVTT import (path/picker/paste, ids/speakers kept, line-named rejection) + export (style block) alongside SRT; fade curves re-verified numerically on real FFmpeg (qsin/tri midpoint RMS ratio). Local: core 85/85 (475 assertions, was 84/469), text 35/35 (229, was 32/208), app audio_depth2 10/10 incl. real-FFmpeg loudnorm measure->gain->re-measure near -14 LUFS, waveform amplitude, extract ffprobe, fade RMS; analyze clean; audio sheet loudness/extract phone screenshots from code (synthetic clip labelled). Device/screen-reader NOT RUN — docs/AUDIO_DEPTH2.md. Credited in the then ~64% recount (superseded by slice-17 recount below) |

| Colour wheels + adjustment layers | (this PR) | Lift/gamma/gain wheels (drag discs + luminance + preserve-lightness) on the shared grade node, Filters > Wheels tab, export one `colorbalance` after curves/before LUT, CPU-still preview with FFmpeg-measured band weights (labelled approximation). Adjustment-layer clips (Filters > Layers: add at playhead, opacity/enable/reset/delete, grade tabs edit the layer) grade every track below them in track order via split/blend at true opacity gated to the layer range (LUT time-gated too; disabled skipped, identity warns, unreadable/missing-LUT refuses); preview lists the layer and CPU still applies it over the base composite (overlay/text above base not layer-graded in preview, labelled), grain/unreadable/second-LUT route to labelled FFmpeg graph still with the identical fragment. Local: render 114/114 (440 assertions, was 109/406), app wheels_adjustment 11/11 incl. real-FFmpeg pixels (wheel direction, layer range gating + opacity mix, overlay-below graded), colour_grade existing suite pass; wheels + layers phone screenshots from code (headless). Device/GPU parity/screen-reader NOT RUN — docs/COLOUR_WHEELS_ADJUSTMENT.md. Percentage not re-credited in this slice |

| Text animation + lyrics highlight | (this PR) | Own in/out/loop presets (fade/slide/scale/typewriter/bounce + pulse/bounce/fade/sway loops, 8 named presets) stored on text clips, Text sheet controls, undoable; one formula set drives preview overlay at the playhead and export drawtext expressions/stepped typewriter segments (Indic conjunct-safe clusters, in+out clamped to clip, unreadable data refuses export). Lyrics mode over manual captions (auto captions AI, skipped): current line highlighted (Matte Lemon default), prev/next dimmed, multi-line cues highlight line-by-line across the cue; Captions sheet controls, one undoable apply to all captions, preview + export share lyricsLinesFor. Local: text package 44/44 (347 assertions, was 35/231), app text_animation 10/10 incl. real-FFmpeg pixels (typewriter reveal, fade, scale, lyrics highlight+dim neighbours; distro FFmpeg locally, pinned LGPL in CI), analyze clean; editor-lyrics + text-animation + captions-lyrics phone screenshots from code (headless, synthetic). Device/screen-reader NOT RUN — docs/TEXT_ANIMATION_LYRICS.md. Percentage not re-credited in this slice |
| Layer animation + effect libraries | (this PR) | Own in (11) / out (11) / combo (9) animation presets for every layer type (base/overlay sampled into the shared motion node, text/shape expressions, audio volume envelope, effect/adjustment maskedmerge strength envelope; rotation refused on drawtext, visual-only disabled on audio) + video (14) / body (8, classic-CV edge/glow, no segmentation model — AI skipped) / photo (8) effect libraries, stackable per clip or as timed ranges, preview=export (graph still for base/range stacks, outline for overlay); pinned FFmpeg allowlist gains the library filters + geq/maskedmerge/deshake/acrossfade already emitted. Local: app layer_animation_effects 11/11 incl. every preset in real FFmpeg + export pixel/audio proof (distro FFmpeg locally, pinned LGPL in CI), analyze clean; layer-animation + effect-library phone screenshots from code (headless, synthetic). Device/screen-reader NOT RUN — docs/LAYER_ANIMATION_EFFECTS.md. Percentage not re-credited in this slice |
| Audio slice 3: own SFX + beat markers/detection + Win/Linux voiceover | (this PR) | Pack 1.2.0 (172 assets): 24 own synthesised SFX (transition/ui/impact/nature/fun, seeded-noise DSP in generate_assets.py, per-effect MIT licence records, generator --check PASS 172), bundled byte-identical, Audio-sheet browser with category filter + preview + add-at-playhead (verified install, undoable, preview=export). Beat markers (manual add/snap/clear, additive `kind:beat` format field, teal chips/ticks) + classic-DSP beat detection on the selected clip (spectral-flux onset + autocorrelation tempo 40-200 BPM, no AI; silence/pad/low-confidence refused, BPM recorded for beat-trim, one undo). Windows voiceover via runner WinMM waveIn -> WAV, Linux via ALSA dlopen -> WAV (honest refusal without device/ALSA), same channel contract as Android/iOS/macOS. Local: audio_sfx_beats 15/15 incl. real-FFmpeg 120 BPM detection + SFX mix RMS, assets 41/41, core 85/85, analyze clean; SFX + beats phone screenshots from code (headless). Real microphone/device NOT RUN — docs/AUDIO_SFX_BEATS.md. Percentage not re-credited in this slice |

| Tracking + cutout depth (slice 4) | (this PR) | Point/object motion tracking + layer attach: classic-CV NCC template tracker in tongcut_track (velocity prediction, sub-pixel refinement, guarded template update, object scale search, occlusion low-confidence flagged, flat seed refused; no AI, rotation not estimated), Effects-sheet seed/run/follow/offset/correct-at-playhead/detach, one undoable `motionAttach` write (PiP/blend clear in same write), preview follows at playhead (overlay outline/text/shape at tracked centre), export piecewise-linear overlay/drawtext/shape expressions from the same samples, unreadable/combining refusals honest. Custom-shape polygon mask (tap-points canvas, even-odd + exact edge distance) + manual brush cutout (keep/erase strokes in order), identical Dart/geq alpha, preview via labelled FFmpeg graph still. Local: colour 64/64 (495 assertions), track 32/32 (340), render 114/114 (440), app motion_tracking 9/9 incl. real-FFmpeg synthetic moving-target tracking through controller + attached-overlay export pixel + polygon/brush export pixels (distro FFmpeg locally, pinned LGPL in CI), analyze clean; motion-tracking + mask-editor phone screenshots from code (headless, synthetic). Real-footage tracking/device/screen-reader NOT RUN — docs/TRACKING_CUTOUT.md. Percentage not re-credited in this slice |
| Keyframe depth (slice 5) | (this PR) | Effect-parameter keyframes (blur/denoise/brightness/contrast/saturation/effect opacity) in Edit > Keyframes, one `EffectKeyframesNode` carrying the whole effect stack (grade basic sliders stripped in, static blur/denoise folded in; brightness/contrast per-frame `geq`, saturation per-frame `hue`, blur/denoise max-branch alpha blend with exact endpoints and labelled intermediate approximation; preview labelled FFmpeg graph still, never unfiltered). Speed sliders log-scale over the full 0.1x-100x; variable-speed audio segmented `atempo` (≤0.5s slices, cap 64, pad/trim to exact slice duration, sync exact at boundaries) in export/preview/extract. Reverse chunked (≤2s chunks, cap 64, no whole-clip buffer) and variable curve + reverse allowed in playback order. Markers (incl. beat) follow ripple delete/trim/duplicate and speed ripple; markers inside ripple-removed content delete with it, undo restores. Local: core 87/87 (492 assertions), render 116/116 (462), motion 56/56 (1850), app keyframe_depth 10/10 incl. real-FFmpeg brightness/saturation/effect-opacity/blur-edge pixels, 0.1x/100x durations, variable-audio tone sync, chunked reverse + variable-curve order; analyze clean (app + core/render lib+test); effect-keyframes + motion keyframes/speed phone screenshots from code (headless, synthetic). Device/screen-reader NOT RUN — docs/KEYFRAME_DEPTH.md. Percentage not re-credited in this slice |

| Text/caption style depth (slice 6) | (this PR) | Per-property stroke/shadow/glow/background controls on text clips (enable/colour/opacity/width-offset-radius-padding each, one `TextDecoration` model stored on the clip; preview offset/blurred shadows + box, export drawtext border/shadow/box with background as its own first pass and glow as layered wide-border passes behind the glyphs, following animation/lyrics timing; legacy caption-preset keys mirrored/read identically, unreadable data refuses export) + per-cue caption styling (Captions sheet "This cue only": size/colour/bold/font/alignment/position + full decoration for one cue, undoable; track-preset applies preserve customized cues and report the count, reset returns a cue to the track style, new cue can be born customized). Local: app text_style_depth 12/12 incl. real-FFmpeg stroke/shadow/glow pixels + customized-cue box vs track-style cue (distro FFmpeg locally, pinned LGPL in CI), analyze clean on touched files; text-decoration + caption-cue-style phone screenshots from code (headless, synthetic). Device/screen-reader NOT RUN — docs/TEXT_STYLE_DEPTH.md. Percentage not re-credited in this slice |

| Export completion (tally slice 1) | #127 | Batch + background queue + cover export: sequential queue from project snapshot, progress/pause/resume/cancel/retry (running-encoder pause desktop/Android; iOS in-process + Windows running-pause refused honestly), Android foreground-service keeper, iOS grace assertion only, cover PNG/JPEG from exact export graph. Queue not persisted across restarts; leaving editor cancels running encode. Real-device background behaviour NOT RUN — docs/EXPORT_QUEUE.md |
| Template slots + photo completion (tally slice 7) | #133 | Template media-slot fill/replace/trim/clear undoable, empty slots refuse export by name; multi-photo collage real-image export (9 max); photo background blur preview=export. Device picker/gallery NOT RUN — docs/TEMPLATE_SLOTS_PHOTO.md |
| Desktop/tablet input (tally slice 8) | #134 | Keyboard shortcut catalogue, native macOS + in-app menus, OS file drag-drop all 5 platforms, media-bin drag to timeline lanes, desktop bin/inspector panels, tablet side panel, stylus hover/pressure/palm-rejection/barrel-button. Real Pencil/S Pen, OS drag-drop, hardware keyboards NOT RUN — docs/DESKTOP_TABLET_INPUT.md |
| Preview parity II (tally slice 10) | #136 (in CI at refresh) | iOS/macOS decoder texture (AVPlayerItemVideoOutput -> CVPixelBuffer, identity graphs only); native-compositor spike + tested capability/parity seam (effected=false, compositor not implemented); Windows/Linux decoder texture assessed, not done. Device playback NOT RUN — docs/DECODER_TEXTURE_PREVIEW.md |
| Crash reporting + perf gates (tally slice 14) | staged | Opt-in crash capture OFF by default, redacted bounded local log, no upload endpoint, Dart/Flutter errors only (no native capture); host perf harness 10 workloads, median vs baseline, CI gate >2x + 5ms. Device crash flow/fps NOT RUN — docs/CRASH_REPORTING.md, docs/PERF_GATES.md |
| Packaging/CI depth (tally slice 15) | staged | Universal macOS arm64+x86_64 bundle built + arch-asserted in CI (host-arch slice executes, other slice not executed); Linux pinned-deps source build (libva/glibc exceptions documented); macOS/Windows/iOS-simulator launch-first-frame e2e in CI (launch only); golden pixel tests (3 renders) + core coverage gate measured 90.76%, floor 90.0%; Windows WinRT native share, Linux fallback (no portal share interface). Signing/notarization/device NOT RUN — docs/PACKAGING_CI_DEPTH.md |
| Docs truth refresh (tally slice 17) | this change | FEATURE_MATRIX/STATUS/BLUEPRINT recount of all 102 blueprint-tally rows against this tree: DONE-wired 78, PARTIAL 20, MISSING 0, EXCLUDED 4. Docs only; no code, no device/readiness claim |
| Beauty MediaPipe integration (slice 18) | staged | Owner approval 2026-12-29: face_landmarker.task float16 v1 bundled (3,758,596 B, SHA-256 64184e22…bc9ff verified vs record + in-app before inference, Apache-2.0 notices in-app/assets), mediapipe_vision ^0.7.0 face_landmarker only, runtime downloads disabled, no metrics opt-out exists (disclosed; Android no INTERNET permission, macOS no network-client entitlement). One application path: panel preview on real clip frame, photo preview/export incl. collage, video export frame pre-render (3,600-frame cap/clip labelled, no-face frames unchanged+counted, detector-unavailable labelled saved-not-applied, body reshape not rendered). Rows 4.3/4.4/8.9 EXCLUDED -> PARTIAL in FEATURE_MATRIX; percentage not re-credited here (recount is coordinator's). Real-face inference/topology-vs-live-output/device/store-label proof NOT RUN — docs/BEAUTY_MODEL_LICENCES.md |

| Slice A parity | #150 | Head `4c5abb1b`, CI 46/46 exact head, merged main `44f12b67`. Row 5.4 DONE-wired; 7.3/7.2/2.7/1.9 improved, stay PARTIAL. Real GPU/device/real-footage/fps/thermal NOT RUN |
| Slice B queue/link/photo/share | #151 | Head `090de655`, CI 52/52 exact head, merged main `26165d97`. Rows 1.5/1.11/3.9/6.11/6.13/9.10 DONE-wired. Real-device grants/bookmarks, Windows suspension, iOS checkpoint, Linux portal NOT RUN |
| Slice C hardening | #152 | Head `1c6d5535`, CI 47/47 exact head, merged main `b9e4ebfb`. Beauty hardening + GPU shader preview (approximation), native crash capture, Linux/Windows/macOS binary e2e. Windows metrics block NOT proven (external connection observed; disclosed). iOS text burn-in refused (no drawtext); iOS app-binary edit/export NOT RUN (in-process export hang). Rows stay PARTIAL |
| Slice D library/goldens/l10n | #153 | Head `e7168402`, CI 46/46 exact head, merged main `71b4edff`. Pack 1.5.0 480 own assets, 10k-ready catalogue architecture (no 10k catalogue bundled), full-screen goldens row 9.8 DONE-wired, semantics traversal, l10n catalog 1,927 merged entries. Native-speaker review + device screen-reader NOT RUN |
| Slice E iOS text/hang/macOS gate | #157 | Head `a4a6a1c7`, CI 54/54 exact head, merged main `b759f2f4`. iOS text/caption/lyrics/word-sticker burn-in via pre-rendered overlay PNGs (no drawtext), complex-timeline tpad/watchdog/cancel-once hang hardening, iOS simulator XCTest + binary e2e green on merged head, macOS arm64-only honest gate (Intel labelled unavailable). Real iPhone/iPad/Mac NOT RUN |
| Slice F preview parity | #158 | Head `78d51a59`, CI 48/48 exact head, merged main `3201647e`. Hand-merged from treeAB base (base caveat in PR). Combined grade 25.015 -> 2.505/255 budgeted, grain YUV model, shaped transitions exact/budgeted, polygon/brush mask GPU. Rows 1.9/2.7/7.2/7.3 stay PARTIAL. Real GPU/device NOT RUN |
| Slice G body/beauty/library | #159 | Head `e1b15177`, CI 53/53 exact head, merged main `1d33eed1`. Body effects 8->16 classic-CV segmentation-free (labelled); beauty anchor-geometry/lighting/adaptive-strength/temporal-smoothing (synthetic proof only); library pack 1.6.0 528 own assets; Android emulator + macOS release-app metrics captures green (unsandboxed harness emitted play.googleapis.com DNS — recorded in docs/BEAUTY_METRICS_CAPTURE.md; Windows/iOS disclosure unchanged). Rows stay PARTIAL. Real-face/device/store NOT RUN |
| Recount docs | this change | FEATURE_MATRIX/STATUS recount at main `1d33eed1` (slices A-G): DONE-wired 85, PARTIAL 16, MISSING 0, EXCLUDED 1 (counts unchanged from A-D; E/F/G advanced PARTIAL rows within PARTIAL); code 92.1% basis below; device/store 0% proven. Docs only |

Main at J4 start: `be186918` (I1–I4 merged, PRs #77–#80).
Main at slice-17 refresh: GitHub main `f1e00cde` (slices 8/9
merged, PRs #134/#135), slice 10 PR #136 in CI, slices 11-16
staged locally, slice 17 = this docs refresh. CI claims always
name the head; do not quote a run for any other commit. This
recount is docs-only and credits no new code beyond the slices
named above.

## Honest completion recount (2027-01-02, slices A-G)

Every one of the 102 blueprint-tally rows was counted from
docs/FEATURE_MATRIX.md at main `1d33eed1`. Result:
**DONE-wired 85 · PARTIAL 16 · MISSING 0 · EXCLUDED 1**
(counts unchanged from the slices A-D recount;
supersedes slice-17 78/20/0/4 and post-beauty 77/24/0/1).

**Code-complete: 92.1%, basis stated.** Denominator =
102 rows − 1 EXCLUDED = 101 in-scope code rows; PARTIAL
counts one half: (85 + 16/2) / 101 = 93/101 = 92.1%.
Strict DONE-only floor 85/101 = 84.2%. Host/CI/emulator/
simulator evidence only.

**Device/store split (separate, never blended):**
real-device proof 0/9 device classes run; no signed
build, notarization, store submission or beta —
**device/store proof 0% proven**. 92.1% must never be
quoted as overall completion; no readiness claim follows.

PARTIAL rows (16, named gaps in FEATURE_MATRIX): 1.9, 2.7,
3.8, 3.11, 4.2, 4.3, 4.4, 4.5, 6.2, 7.2, 7.3, 8.5, 8.9,
9.4, 9.5, 9.7. EXCLUDED (1): 7.4 effected native
compositor. Blockers to 100% include those rows plus:
real-device runs all platforms; iOS real-device complex
timeline export + text burn-in proof (simulator green,
slice E); Windows/iOS MediaPipe metrics disclosed, block
not proven (macOS/Android release capture green on
emulator/runner, slice G — not physical device); real-face beauty
accuracy/fps/thermals; physical GPU shader proof;
native-speaker PA/HI review; device TalkBack/VoiceOver;
signed/notarized/store/beta builds (owner go-ahead);
10,000+ template catalogue not bundled (528 own assets, pack 1.6.0 slice G +
10k-ready architecture only).

## Remaining work after slice 17

EXCLUDED gates (nothing silently dropped; owner/architecture
decisions first, then code): AI features (owner skip);
beauty landmark-model approval then beauty application
integration (rows 4.3/4.4/8.9); device/store/signing/beta
proof (0/9 classes, signed builds, notarization, submission);
native-speaker EN/PA/HI review; 10,000+ worldwide templates
(owner-later); effected native GL/Metal compositor (row 7.4,
seam only); Windows/Linux decoder texture (row 7.6
remainder); blue-despill shader preview is inside PARTIAL
5.4 below.

Slice-18+ candidates (the PARTIAL rows above, if owner wants
them closed): persisted/cross-project export queue + iOS/
Windows running-pause; shaped-transition exact preview;
body-effect segmentation (needs model decision, AI-adjacent);
photo-effect library in photo-mode screen; larger library
content + hosted pack download (needs store/server decision);
beauty GPU shader on synthetic frame; blue despill/expand in
shader; denoise/grain shader parity; extreme-HSL grade parity;
native crash capture; edit/export e2e from iOS-sim/macOS/
Windows binaries; full-screen goldens at 3 sizes; Linux share
(revisit if a portal share interface lands); media link choice
on mobile pickers + recursive folder relink. No in-scope row
is MISSING, so none of these is a missing feature — each is
depth on a wired feature.

Owner-gated, unchanged: beauty model approval (four decisions
in docs/BEAUTY_MODEL_LICENCES.md), signed/store go-ahead +
secrets + route choices (docs/RELEASE_CHECKLIST.md), beta
go-ahead, external native-speaker + licence review. Accounts/
Mac are ready; execution is not done. Priority (owner,
2026-12-27/28): whole code per blueprint first, physical-
device testing after, 10,000+ templates later.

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
  export). Shader range effects were not implemented at L1;
  range blur/preset are shader-carried since #122 (see below).
- Preview audio playback (M1, #92, merged): play renders the
  audible mix from the playhead with the export FFmpeg rules
  (mute/solo/hidden, clip volume + volume keyframes, fades,
  trim/speed/reverse, delay + amix normalize=0) and plays it
  synced to the playhead; pause/seek/edit stop and re-render.
  Local: flutter analyze clean, flutter test 117/117 (11 new
  preview_audio incl. real-FFmpeg mix RMS: half-volume ratio
  0.5, muted silent). Native players (Android MediaPlayer,
  iOS/macOS AVAudioPlayer) compile-checked by CI only;
  device playback NOT RUN — docs/PREVIEW_AUDIO.md.
- Mobile drafts + photo export (M2, #94, merged): mobile drafts
  resolve to app-support storage (no temp fallback; failure is an
  honest error), photo sessions render to PNG and publish to the
  gallery/Photos/desktop exports path, with beauty/sticker/
  gamma-hue warnings surfaced. Proven by local tests + exact-head
  CI as recorded in the M2 row; real-device behaviour NOT RUN.
- Design screenshots from code (M3, #93, merged): 15 headless
  renders of the real screens (see M3 row). Headless renders are
  not device screenshots and prove no device behaviour.
- Device smoke harness mechanics (J4): synthetic media generation
  and checklist record/validate/summarize, self-tested in CI.

- Pro-tools wiring (N4a–N4e, #97/#99/#100/#101/#104): colour
  grade, motion keyframes/speed/transitions, caption SRT +
  styles, EN/PA/HI switcher, audio EQ/denoise/voice/ducking/
  voiceover code, masks/chroma/blend/PiP/stabilization/optical
  flow — all undoable app state consumed by preview layers and
  the export planner, host-proven with synthetic real-FFmpeg
  exports as recorded per PR above. No package is model-only
  any more. Device behaviour for every one of these: NOT RUN.
- Export breadth (N5a, #98): nine format presets with live
  capability verdicts, synthetic per-format exports
  ffprobe-verified on host; release desktop staging fail-closed
  in workflow config (validator 632/0), release workflow itself
  NOT RUN.
- Desktop bundled FFmpeg (N2, #96): in-bundle binaries verified
  in CI on Linux/Windows/macOS runners (clean env, synthetic
  encode, ffprobe). Not a clean-machine or GUI run.
- E2E proof (N6, #102): host pixel/audio-asserted pipeline in CI
  plus Android-emulator app-binary export and Linux headless
  launch smoke. Emulator/Xvfb evidence only.
- Since the 58% recount (#108–#116): scale-keyframe export fix
  with pixel proof, iOS-release staging + macOS pinned deps,
  real Settings, generated proxy files (host synthetic proof
  8/8), 148-asset pack, SVG stickers in preview+export, music
  browser + save-own-template, native share sheet + music
  auto-loop/beat-grid trim — host/CI evidence as recorded per
  row above; every device behaviour in that list is NOT RUN.
- Since the 62% recount (#118/#121/#122/#123): canvas depth
  with host pixel proof, timeline ripple/duplicate/replace/
  freeze/reverse/markers with real-FFmpeg export proof,
  shader-preview parity measured on a synthetic frame (mean
  abs diff ≤3.91/255, tolerance 4.0; denoise/despill/grain
  stay on labelled FFmpeg graph still), waveform/loudness/
  extract + WebVTT with real-FFmpeg loudnorm re-measure —
  host/CI evidence as recorded per row above; every device
  behaviour in that list is NOT RUN. #119/#120 earn no credit.
- Decoder-texture preview (#106): Android identity-graph
  selection/fallback logic host-proven (23/0/0), CI 13/13 on
  exact head `76ca0ece`; device playback NOT RUN.

## NOT RUN / not claimed

1. **Any real-device run, on any platform** — install, launch,
   import→edit→export, beauty, performance: all NOT RUN
   (docs/DEVICE_MATRIX.md). Fill it only via docs/DEVICE_SMOKE.md.
2. Android app import/export on a real device (J2 bundles FFmpeg +
   picker + MediaStore publish, emulator-proven in CI; physical
   device NOT RUN). iOS: K1 bundles FFmpeg in-process +
   PHPicker/Files import + Photos save, simulator-proven in CI;
   real iPhone/iPad NOT RUN, picker UI not automated.
3. Real GPU/device preview frame vs export parity (#122 parity
   is CPU-reference vs FFmpeg on a synthetic frame, headless). Decoder-texture
   frame source: Android + iOS/macOS identity-graph
   implementations landed (compile/CI + host selection tests
   only; device playback/seek NOT RUN), effected graphs still
   take the FFmpeg-still shader path because Flutter shaders
   cannot sample external textures and no native GL/Metal
   compositor exists yet (slice-10 spike + seam only), and
   Windows/Linux decoder texture is not implemented
   (EXCLUDED, assessed slice 10).
   Headless compile ≠ device GPU proof — docs/DECODER_TEXTURE_PREVIEW.md.
4. Native FFmpeg device proof: Android arm64 bundled in-app (J2,
   emulator x86_64 proof), iOS device-arm64 bundled in-app (K1,
   simulator execution proof, unsigned device packaging only),
   desktop FFmpeg bundled
   into the desktop bundles since N2 (CI-verified in-bundle;
   clean-machine GUI run NOT RUN; macOS pinned deps
   libopenh264/kvazaar/vpx/SVT-AV1/Opus/MP3/libass/dav1d/webp
   build from DEPS_PIN.txt since the packaging slice, universal arm64+x86_64 bundle built + arch-asserted in CI
   since slice 15, host-arch slice executes only);
   H.265 software
   path (Kvazaar) on devices and hardware encode on devices NOT
   PROVEN. External deps **are** pinned: `native/ffmpeg/DEPS_PIN.txt`
   has 17 deps with version + URL + SHA-256 and zero TODO rows
   since J3, gated by check-deps-pin in CI (the pre-J3 TODO line
   here was stale); shipping builds source-building at those pins
   is still a release gate.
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
8. Asset depth beyond own pack 1.4.0 (326 assets, licence
   manifest, docs/ASSET_PACK.md) is starter-scale vs a premium
   library; downloadable packs are local-file import only (no
   store/server); 10,000+ templates owner-later. Native-speaker
   l10n review NOT RUN. Device rendering/export NOT RUN.
   (Settings is a real screen since #110 — docs/SETTINGS.md;
   proxies since #111, share sheet since #116, all device
   NOT RUN.)
9. Performance gates: host regression harness landed (slice 14 —
   10 synthetic workloads, median vs committed baseline, CI gate
   >2x + 5ms, docs/PERF_GATES.md; opt-in local crash reporting
   alongside, docs/CRASH_REPORTING.md). Device preview fps,
   1080p/4K export time, peak memory, low-end proxy smoothness —
   still unmeasured on hardware (NOT RUN).

10. Remaining depth gaps are exactly the 20 PARTIAL rows in
    the slice-17 recount (docs/FEATURE_MATRIX.md) plus the
    EXCLUDED gates; no in-scope blueprint row is MISSING.
    Beauty not applied (item 5); effected preview still-based
    (native compositor EXCLUDED). Real microphone capture,
    language persistence and picker flows on hardware: NOT RUN.

## Owner decisions pending (nothing below is bundled/submitted)

- **Beauty landmark model** (docs/BEAUTY_MODEL_LICENCES.md):
  recommended **MediaPipe Face Landmarker** (`face_landmarker.task`
  float16 v1, ~3.8 MB, 478 points) via Google's official
  `mediapipe_vision` Flutter package — Apache-2.0 code *and*
  weights, on-device, all five platforms. **Not bundled**; the
  L3 adapter is fail-closed until the owner approves: (1)
  bundling + notices, (2) 478-point topology, (3) beauty
  platform floors (Android API 28+, macOS 14+ Apple Silicon;
  feature-gating vs raising the app floor), (4) store/privacy
  disclosure wording. Rejected: dlib and InsightFace weights
  (non-commercial), face-api.js and OpenCV LBF (unclear weights
  licence), ML Kit / Apple Vision (not five-platform), YuNet
  (5 points, insufficient). Until approved, beauty preview is
  a labelled synthetic face and export warns beauty is not
  applied; beauty must not be advertised as applied.
- **Signed/store release** (docs/RELEASE_CHECKLIST.md): no
  signed build, beta or submission on any platform; the
  dispatch-only `release-builds.yml` has NOT RUN and never
  submits. Exact remaining steps and CI secret *names* are in
  the checklist; every submission is owner go-ahead gated.
  Windows certificate / Microsoft Store account and Linux
  channel (Flathub/AppImage/GPG) decisions are unconfirmed;
  macOS route (Mac App Store vs Developer ID notarized DMG)
  undecided.

Slice issues stay open until their device/CI gate is proven, even
where model+tests merged.

- **10,000+ worldwide templates (later, owner note 2026-12-27)**:
  templates must scale beyond the Punjabi starter set to 10k+
  worldwide (categories/search/packs/download-on-demand,
  architecture ready, content expansion later; current focus
  unchanged). Detail: docs/ASSET_PACK.md roadmap backlog.
- **Priority (owner, 2026-12-27): first a 100% working version**
  — end-to-end working app, device-ready, tested, store-ready
  build — before template expansion.

## Slice D (library depth 2, goldens, semantics, l10n audit)

Pack 1.5.0: 326 -> 480 own/generated assets (templates 64,
transitions 56, filters 72, stickers 128, text styles 36, music
32, SFX 72, LUTs 20; previous 326 byte/licence unchanged,
generator --check PASS 480, bundled byte-identical). LibraryIndex
search/facets/pagination architecture proven on bundled pack +
synthetic 10,000-entry catalogue; local pack import cap raised
to 10,000 assets under unchanged byte caps (1,500-asset import
tested, 10,001 refused); Templates search + facet chips +
virtualised grid; manifest-driven catalogue loaders. No hosted
store/server/account; no 10k catalogue bundled or claimed.
Full-screen goldens: home/editor/templates at phone/tablet/
desktop (9) plus existing 3 renders, tolerance compare in CI
golden job. Automated semantics-tree traversal (home/editor/
templates/settings/photo + PA home) found/fixed unlabelled
add-clip, marker and switch nodes and the squeezed editor title
heading. l10n consistency audit: catalog 1,920 EN templates in slice D (1,927 after A/B/C hand-merge)
each PA+HI, parity rules + every pack asset name/category
localised, hardcoded share/mute/lock/marker tooltips localised.
NOT RUN: native-speaker PA/HI review, device TalkBack/VoiceOver
traversal, real-device rendering/export/search/import
performance, store/server download (none exists). Percentage
not re-credited in this slice; coordinator recounts.
