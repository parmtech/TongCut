# TongCut feature matrix — cross-platform truth record

Updated 2026-12-27 against main `19c13d52` (merge of PR #123
audio depth 2; since the ~62% recount at `dabae11a` (#116):
canvas depth (#118), template backlog (#119, no credit),
template-button wrap fix (#120, no credit), timeline
completeness (#121), shader-preview parity (#122), audio
depth 2 (#123); 0 open PRs at this refresh). The current
product is the Flutter app in `apps/tongcut` for Android,
iPhone/iPad, Windows, Mac and Linux, with own code and own
assets only (CapCut-inspired UX, no CapCut code or assets).
AI features are skipped for now by owner decision; hooks may
exist, no AI feature is claimed.

Honest overall completion is **~64%** (2026-12-27 recount,
range 61–67%; method and layer scores in docs/STATUS.md),
up from ~62% at main `dabae11a`, ~58% at main `2d9bc038` and
~44% at main `55974f38`. The latest rise is canvas depth
(#118), timeline completeness (#121), shader-preview parity
(#122) and audio depth 2 (#123) on host/CI evidence only;
#119/#120 earn no credit.
What still
caps the number: beauty is not applied to real footage (no
model bundled), effected preview is still-based, and the
entire real-device/signed/store layer is NOT RUN. Exact
evidence tallies live in docs/STATUS.md; device evidence in
docs/DEVICE_MATRIX.md.

## How to read this file

- **Wired** — reachable in the app UI and consumed by preview
  and/or the export planner, proven only to the level stated
  (host tests, synthetic media, emulator, or simulator). Wired
  never implies real-device proof: **no real-device run has
  happened on any platform**.
- **Model-only** — package/model logic with tests, but not
  imported by `apps/tongcut/lib`, so a user cannot reach it.
  No whole package is model-only any more; individual features
  below still are.
- **NOT RUN / not done** — not executed, not bundled, or absent.
  Nothing in this state may be claimed as working.

## Platforms and engines

| Area | State | Truth |
|---|---|---|
| Android app + bundled LGPL FFmpeg (arm64-v8a) | Wired | FFmpeg/ffprobe staged in APK, gallery/Files picker import (copy to app-private), MediaStore Movies/TongCut publish, `h264_mediacodec` export. Proven: CI packaging contents + x86_64 emulator (API 34) launch/ffmpeg/MediaCodec synthetic export/publish + N6 emulator e2e edit→export. Real device NOT RUN; picker UI not automated |
| iOS app + bundled LGPL FFmpeg | Wired | Device-arm64 + sim-arm64 dynamic XCFrameworks, in-process fftools, `h264_videotoolbox` export, PHPicker/Files import (no Photos read permission), Photos add-only save, privacy manifests + licence notices in app. Proven: unsigned device packaging contents + simulator XCTest. Real iPhone/iPad NOT RUN; HEVC end-to-end NOT RUN (compiled/probe-recognised only); iPad layout NOT RUN; iOS release job stages XCFrameworks since #109 but the release workflow itself has NOT RUN |
| Linux desktop | Wired (CI-proven) | Bundled pinned LGPL FFmpeg inside the app bundle since N2 (resolver prefers bundled, fail-closed staging, CI verifies in-bundle binaries clean-env); host import→edit→preview→export proven with synthetic media incl. N6 pixel/audio asserts; Linux bundle headless launch smoke under Xvfb in CI. No real-desktop GUI / clean-machine run recorded |
| Windows | Wired (CI-proven) | Bundled LGPL FFmpeg (MSYS2 UCRT64, MF/D3D11VA + NVENC/QSV/AMF compiled in) staged beside `tongcut.exe`, in-bundle verify in CI; unsigned CI release build. No Windows app run/export on a real machine recorded; MF/NVENC/QSV/AMF hardware encode NOT PROVEN (GPU-less runner) |
| macOS | Wired (CI-proven) | Bundled FFmpeg in `Contents/Resources/ffmpeg` with pinned deps (libopenh264/kvazaar/libvpx/SVT-AV1/Opus/MP3/libass/dav1d/webp) since #109, in-bundle verify in CI; unsigned CI release build, host-arch only (universal bundle NOT RUN). No macOS run on a real Mac; sandboxed-app helper spawn NOT RUN; Developer ID/notarization NOT RUN |
| Encoder ladder | Wired (probe-gated) | LGPL-clean FFmpeg only (no libx264/libx265 in bundled builds); availability by trial encode, never by listing. H.264 hardware-first with OpenH264 fallback; H.265 Kvazaar software fallback; VP9/AV1 software paths. Device hardware encode NOT PROVEN — see native/ffmpeg/ENCODER_MATRIX.md |
| Signed builds / stores / beta | NOT RUN | No signed production build on any platform, no store submission, no beta distributed, `release-builds.yml` dispatch-only and never run as a release build. Configs and listing drafts only — see docs/RELEASE_CHECKLIST.md |

## Home, drafts, templates, photo

| Area | State | Truth |
|---|---|---|
| Drafts | Wired | Real `.tongcut` drafts: atomic save, rename/duplicate/delete, corrupt drafts surfaced with parse error, debounced autosave + crash-recovery banner. Mobile drafts root is app-support storage since M2 (Android filesDir/drafts, iOS Library/Application Support/drafts; no temp fallback, resolution failure is an honest error). Device persistence NOT RUN |
| Templates | Wired | Templates screen over the own asset pack (40 templates incl. wedding/Punjabi/business/reel + worldwide travel/sport/food/education/music/nature/family/fashion/technology/celebration/portrait, category filter, bundled byte-identical, drift-tested); instantiating a template creates a real saved draft recording filter/transition/text-style ids. Media-slot flow wired (slice 7): fill/replace/trim/clear per slot from bin/file/picker, undoable, template grade+transition apply on first fill, empty slots refuse export by name — docs/TEMPLATE_SLOTS_PHOTO.md. Save-own-template + export/import file wired (#114), native share sheet Android/iOS/macOS + Windows/Linux folder fallback wired (device share NOT RUN) — docs/MUSIC_TEMPLATES.md, docs/SHARE_MUSIC_LOOP.md |
| Photo editor | Wired | Crop/rotate/flip/filter+strength/beauty strengths/text+sticker records/collage math, session save/reload, preview. Photo export renders PNG (4096px cap, temp+rename) and publishes to gallery/Photos/desktop exports, with beauty/gamma-hue warnings. Photo beauty is recorded, not rendered; own SVG shape stickers drawn in preview + PNG export; background blur wired (blurred cover-fill behind sharp fitted photo, preview = export, slice 7 — docs/TEMPLATE_SLOTS_PHOTO.md). Real device NOT RUN |
| Settings | Wired | Real Settings screen: EN/PA/HI language, export defaults (format+tier preselected in export dialog), proxy-editing + autosave toggles (wired), storage sizes + cache clear, large-text respect, privacy, about/version/licences; persisted merged with language in one settings file. Device persistence/large-text/screen-reader NOT RUN — docs/SETTINGS.md |
| Crash reporting (opt-in) + perf gates | Wired (host) | Crash capture OFF by default; when on, Flutter/platform/zone errors save to a redacted bounded local log (max 10, ≤32 KiB, paths/media names/emails removed), next-launch notice, view/share/delete in Settings → Privacy. NO upload endpoint — share only by explicit tap. Host perf harness: 10 synthetic workloads (500-clip split/trim/undo/serialize, preview resolve, grade bake, export planner, sticker raster, catalog, shell first-frame pump), median-of-N vs committed baseline, CI gate fails only >2x + 5ms, JSON artifact. Device crash flow, device fps/export time: NOT RUN — docs/CRASH_REPORTING.md, docs/PERF_GATES.md |
| Localisation EN/PA/HI | Wired (partial coverage) | `tongcut_l10n` is an app dependency; home nav/entries/settings, editor tool labels, import/export dialogs, transport/canvas and captions headings localised; labels without a catalog key stay English. Native-speaker review NOT RUN; screen-reader traversal in PA/HI NOT RUN |

## Editor tools (all 9 wired; depth gaps listed)

| Tool | Wired in app | Model-only / not done |
|---|---|---|
| Edit / timeline | Split at playhead, trim handles (+ ripple-trim toggle), drag reorder, magnet snapping, zoom, scrub, undo/redo, autosave drafts; keyframes (position/scale/rotation/opacity/volume + effect parameters blur/denoise/brightness/contrast/saturation/effect opacity, graph, easings; preview via labelled FFmpeg graph still, blur/denoise intermediate frames are a labelled blend), speed presets + 5-point custom curves with ripple over the full 0.1x-100x log-slider range, variable-speed audio segmented atempo (sync exact at slice boundaries), xfade-equivalent transitions, PiP overlay transform (N4b/N4d); ripple delete, duplicate (ripple insert), replace media keeping timing/effects (wrong-kind/too-short/missing refused), freeze frame at playhead (held frame, silent audio), reverse (chunked `reverse`/`areverse` export, bounded memory, variable curve + reverse in playback order, labelled still preview), markers add/name/jump/delete with ruler ticks following ripple delete/trim/duplicate and speed ripple — all undoable, timeline toolbar + Clip sheet (#121, docs/TIMELINE_COMPLETENESS.md) | Markers follow ripple on the edited track (reorder repack does not remap markers); device NOT RUN — docs/KEYFRAME_DEPTH.md |
| Filters / colour | Filter presets + own pack filters (24, applied via shared grade with `packFilterId` recorded) + Adjust (12 sliders) / 6-band HSL / master+R/G/B curves / bundled + imported `.cube` LUTs, in shared graph + export; full grade live in shader (HSL/curves/wheels/LUT baked lattice, vignette/sharpen/grain uniforms; preview parity I, docs/PREVIEW_PARITY.md) | Pack-filter grade mapping approximates hue via temperature/tint (labelled); shader grade vs FFmpeg export close, not pixel-identical (extreme HSL measured mean 24.3/255, labelled) |
| Audio | Add from bin, volume/fades (linear/smooth curves, crossfade-into-next), mute/solo, preview-audio mix synced to playhead (M1), 3-band EQ, noise reduction, voice presets, voice/music ducking, voiceover recording code (Android/iOS/macOS native + Windows waveIn + Linux ALSA runners, honest refusal without device/ALSA), own-music auto-loop to timeline end + beat-grid trim from recorded/set/detected BPM, own SFX library (48 synthesised effects, licence records, category browser), manual beat markers + classic-DSP beat detection (no AI, low-confidence refused) — one preview=export compiler (N4e); timeline waveform peaks (FFmpeg PCM decode, hash-cached, generating state labelled), loudness normalisation per clip + project (loudnorm measure -> exact measured gain, preview=export), extract audio to track/WAV file (#123, docs/AUDIO_DEPTH2.md) | SFX/music depth is 48 SFX / 16 loops (pack 1.4.0), still below premium-library scale. Real microphone capture + device waveform/loudness/extract NOT RUN |
| Text | Text clips: bundled OFL fonts incl. Gurmukhi/Devanagari, bold, box, size, position, colour, duration; drawn in preview at export position, burned via drawtext; caption style presets add stroke/shadow/box/anchors; 12 own pack text styles (Punjabi/Hindi/wedding/business/reel) apply in the Text sheet and record `textStyleId` | Text animation, lyrics mode — not wired |
| Stickers | Own word/symbol glyph catalogue + 24 pack word stickers (8 Punjabi, 4 Hindi, 12 English; glyph-verified in bundled fonts), size/duration, media-less drawtext in export | 36 own SVG shape stickers rendered in Stickers sheet + editor/photo preview, composited into video export (in-app rasterised PNG + FFmpeg overlay) and drawn in photo PNG export; 14 own animated stickers (declarative keyframed format, live sheet previews, playhead preview, per-frame raster sequence overlay in export, loop/ping-pong/once, missing asset refuses export — docs/ANIMATED_STICKERS.md); device NOT RUN |
| Effects | Per-clip blur/denoise + timed effect-range clips composited in export; masks (circle/rect/linear/custom polygon/brush cutout, feather), chroma key, blend modes, PiP, stabilization (`deshake`), optical-flow slow-mo (`minterpolate`), point/object motion tracking + layer attach (classic-CV NCC, no AI; overlay/text/sticker, follow scale/rotation, manual correction, low-confidence flagged) per-clip in export (N4d + slice 4, docs/TRACKING_CUTOUT.md); base mask/chroma + green despill, per-clip blur/denoise (labelled bilateral approximation) and range blur/preset/denoise apply in shader preview with measured parity (docs/PREVIEW_PARITY.md); range/adjustment grade the whole stage incl. overlay/text via whole-frame pass where Impeller runs, else base frame labelled; layer animation in/out/combo (own presets, every layer type: base/overlay via sampled motion node, text/shape via expressions, audio volume envelope, effect/adjustment strength envelope) + video (14) / body (8) / photo (8) effect libraries, stackable per clip or as timed ranges, preview=export (docs/LAYER_ANIMATION_EFFECTS.md) | Body effects are classic-CV edge/glow/trail (no segmentation model, AI skipped); blue despill / despill expand and library stacks preview as labelled FFmpeg graph still; overlay blend/PiP/stabilize/library outlined in preview, export-applied; polygon/brush masks preview via labelled FFmpeg graph still (identical geq alpha); tracking rotation not estimated by NCC (follow-rotation = corrected/point-pair tracks; drawtext follow-rotation refused); rotation presets refused on drawtext layers; real-footage tracking + device NOT RUN |
| Captions | Manual caption clips; SRT + WebVTT import (path/picker/paste, strict line-named rejection) + SRT/WebVTT export (ids/speakers/style block kept); 7 style presets in preview + drawtext export (N4c, docs/AUDIO_DEPTH2.md) | Per-cue styling absent. Auto captions are AI: skipped |
| Beauty | Panel: presets, 28 sliders, swatches, before/after hold+split, per-clip settings saved undoable | Preview is a labelled synthetic CPU face, not the user's clip; export warns "saved but not applied"; no landmark model bundled (see Beauty below) |
| Canvas | Wired | Ratio incl. original/custom, crop/rotate (quarter+fine)/flip/zoom-pan, background colour/blur-fill/image, frame border (solid/double) — undoable, preview=export graph, host pixel proof; blur/image backgrounds preview live in the shader (missing image: labelled graph still); device NOT RUN — #118, docs/CANVAS.md |
| Desktop/tablet input | Wired | Keyboard shortcuts (undo/redo, split, duplicate, delete/ripple, play/pause, seek/frame-step, markers, clip navigation, zoom, import/export/save-template, help; Ctrl+Cmd variants, one catalogue feeding shortcuts+menus+help), native macOS menu bar + in-app menu bar elsewhere (same groups/actions/enabled state), OS file drag-drop import on all 5 platforms via own `file_drop` channel (macOS/iOS/Android copy into app imports, Windows OLE IDropTarget, Linux Gtk uri-list; payload validated, 64/drop cap, refusals counted+named), media-bin drag onto timeline lanes at drop time/track (wrong-lane/locked/overlap refused, undoable), desktop media-bin panel + inspector (editable volume/opacity, clip actions), tablet tabbed Tools/Media/Inspect side panel, stylus/Pencil hover line, light-pressure fine trim, palm rejection, barrel-button clip actions — docs/DESKTOP_TABLET_INPUT.md | Real Pencil/S Pen, real OS drag-drop, hardware keyboards, macOS sandbox copy: NOT RUN (device layer); tilt read but drives no edit |
| Project/media depth + effect plugins | Wired | Link-vs-copy import choice (per-import + remembered Settings default; Android/iOS picker imports always copies, labelled), identity (size/mtime/SHA-256) recorded additively in schema v1, bin rebuilt on draft open, missing/changed media banner with export refused naming files, relink one (validated, warnings confirmed, undoable) + relink-all from folder (hash/name+size/name, ambiguous held) + accept-changed. Declarative effect plugin API v1.0: registry, version negotiation, typed params, allowlisted graph ops, no dynamic code loading; missing plugin labelled, export refuses by name; own sample plugin (Lemon glow, Soft vignette) preview=export — docs/PROJECT_MEDIA_DEPTH.md, docs/EFFECT_PLUGIN_API.md | Real-device picker/relink NOT RUN; folder relink one level; template-slot/bundled imports keep existing reference recording |

## Preview and export

| Area | State | Truth |
|---|---|---|
| Preview frame source | Wired (identity texture + still fallback) | Android decoder texture (MediaPlayer/MediaCodec → SurfaceProducer) and iOS/macOS decoder texture (AVPlayerItemVideoOutput → CVPixelBuffer → FlutterTexture, slice 10) for visually-identity graphs only; effected graphs take the FFmpeg-still GPU-shader/CPU-reference path with the reason labelled, never the raw clip (#106). Flutter shaders cannot sample external textures, so effected live-video preview needs a native GL/Metal compositor — spike + tested capability/parity seam only, not implemented. Desktop decoder texture not implemented (assessed: Media Foundation/GStreamer native plugin required). Device playback/seek/fps NOT RUN |
| GPU shader preview | Wired (headless-proven) | Base + whole-frame fragment shaders driven by uniforms/LUT textures from the same render graph export uses (full grade baked lattice, canvas geometry/backgrounds, motion, blur, denoise approximation, mask/chroma+green despill, grain, range/adjustment over whole stage — measured mean abs diff ≤3.91/255 vs FFmpeg on synthetic frame for budgeted cases, tolerance 4.0; docs/PREVIEW_PARITY.md); compile/paint headless in widget tests; blue despill/expand, missing LUT/background, text/polygon-mask/animated-keyframe graphs preview as labelled FFmpeg graph still. Real GPU/device frame, Impeller whole-frame on device, preview fps, thermal: NOT RUN |
| Preview/export parity | Measured on host only | CPU-reference vs FFmpeg: colour-only mean abs diff ~1.0/255, full graph ~6.3–6.6/255; N6 asserts preview graph hash = export graph hash and pixel/audio content of the export. No device GPU frame vs export parity anywhere |
| Export dialog | Wired (broad) | MP4·H.264/H.265, MOV·H.264/H.265, WebM·VP9, MP4·AV1, GIF, MP3/WAV audio-only; 720p/1080p/2K/4K, fps 24–60, MP3 bitrate, size estimate, live encoder-probe capability verdict with refused presets disabled + reason; progress/cancel, temp→final, gallery/Photos publish on mobile (N5a); Share button shares the completed file via native sheet (Android/iOS/macOS) or honest folder fallback (Windows/Linux), device NOT RUN. Batch export (tick-box presets, sequential background queue from a project snapshot, per-item capability refusal reported), background export with progress/pause/resume/cancel/retry (running-encoder SIGSTOP pause on desktop/Android; iOS in-process + Windows running-pause refused honestly, queued jobs holdable everywhere; Android foreground-service keeper, iOS grace assertion only, desktop while-app-open), and cover/thumbnail PNG/JPEG export from the exact export graph at a chosen instant — docs/EXPORT_QUEUE.md; real-device background behaviour NOT RUN; audio-only still composites then sinks the video graph |
| E2E proof | Wired in CI | N6 host proof (pixel/audio asserts, fails instead of skipping in CI) + Android-emulator app-binary edit→export + Linux headless launch smoke. iOS simulator/macOS/Windows app-binary e2e NOT RUN; emulator/Xvfb are not device evidence |
| Proxy editing | Wired (host-proven) | Toggle on: half-scale preview + generated hash-keyed proxy files for large/4K sources via bundled FFmpeg into cache (progress/cancel, validated reuse, corrupt-cache regeneration), preview reads proxy, export always original with guard; cache clear covers proxies. Synthetic real-FFmpeg host proof 8/8; on-device generation + low-end smoothness NOT RUN — docs/PROXY.md |

## Beauty

Model-only + synthetic, end to end — still the single largest
premium-feature gap. Pipeline math is proven on a synthetic
468-point fixture; the panel UI drives a labelled synthetic CPU
face; the MediaPipe Face Landmarker adapter is fail-closed with a
licence record (Apache-2.0 code+weights, 478→468 conversion,
synthetic fixture proof). **No landmark model is bundled.**
Recommended option for owner approval: **MediaPipe Face
Landmarker** (`face_landmarker.task` float16 v1, ~3.8 MB,
478 points) via Google's official `mediapipe_vision` package —
the only candidate permissive in code *and* weights, on-device,
five-platform. Rejected: dlib / InsightFace (weights
non-commercial), face-api.js / OpenCV LBF (unclear weights
licence), ML Kit / Apple Vision (not five-platform), YuNet
(5 points). Owner must still approve bundling + notices,
478-point topology, beauty platform floors (Android API 28+,
macOS 14+ Apple Silicon; gating vs app-floor raise) and
store/privacy disclosure — docs/BEAUTY_MODEL_LICENCES.md.
Beauty is not applied to real clips, photo, or export. Real
face, GPU beauty shader compile/run, real-time fps,
preview=export beauty parity: all NOT RUN.

## Assets

| Area | State | Truth |
|---|---|---|
| Own asset pack 1.4.0 | Wired | 326 own/generated assets (40 templates, 40 transitions, 48 filters, 98 stickers, 24 text styles, 16 music loops, 48 SFX, 12 LUTs; 5,479,969 asset bytes) with per-asset licence manifest (SHA-256, MIT, no UNKNOWN; earlier records byte-unchanged). 326/326 bundled byte-identical into the app and drift-tested; every category applies in UI through preview=export paths. Shape SVGs render in preview + export (in-app rasterised PNG overlay); shaped-transition preview blends generically (export exact xfade) — docs/ASSET_PACK.md |
| Font pack | Wired | Bundled OFL fonts (Noto Sans/Gurmukhi/Devanagari + Bebas Neue, licences in-app) used by text/sticker/caption rendering and drawtext |
| Larger/premium packs, user templates | Partial | Save-own-template + export/import/share file wired (#114/#116, device NOT RUN); downloadable packs wired as user-picked local `.tongcut-pack.json` import in Settings (slice 16: fail-closed validation, version rules, merged catalogues, uninstall; no store/server/account — a pack file is downloaded/copied by the user); 10,000+ template catalogue remains owner-later backlog |

## Explicitly not claimed

- Any real-device run, on any platform (9/9 device classes
  NOT RUN in docs/DEVICE_MATRIX.md); performance gates
  (preview fps, 1080p/4K export time, peak memory, low-end
  proxy smoothness) unmeasured everywhere.
- Real microphone capture, real-face beauty, hardware encode
  on real GPUs, decoder-texture playback on hardware.
- Screen-reader traversal (TalkBack/VoiceOver/Narrator/Orca),
  large-text and touch-target behaviour on devices — checklist
  only.
- Signed production builds, notarization, store submission,
  beta — configs/drafts only.
- AI features of any kind (skipped for now by owner decision),
  including auto captions.
- Anything from the legacy Android alpha: it is superseded and
  is not evidence for any row above.
