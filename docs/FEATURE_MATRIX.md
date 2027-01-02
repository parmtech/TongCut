# TongCut feature matrix — cross-platform truth record

Updated 2027-01-02 (slices A-G landed + recount). Base:
GitHub main `1d33eed1` (slice G PR #159 merged; slice F
PR #158 merged main `3201647e`, slice E PR #157 merged main
`b759f2f4`, slice D PR #153 merged main `71b4edff`, slice C
PR #152 merged main `b9e4ebfb`, slice B PR #151 merged main
`26165d97`, slice A PR #150 merged main `44f12b67`). CI on
exact merged heads: #150 46/46, #151 52/52, #152 47/47,
#153 46/46, #157 54/54 (head `a4a6a1c7`), #158 48/48
(head `78d51a59`), #159 53/53 (head `e1b15177`). Own
code/assets only, CapCut-inspired UX, no CapCut code/assets.
AI features skipped by owner decision; hooks only, no AI
feature claimed. No real-device run has happened on any
platform; nothing here is a readiness claim. Windows
MediaPipe metrics block is NOT proven (external Google
connection observed in CI capture; disclosed, owner approved
fallback 2026-12-29); iOS metrics disclosed; Android
(no INTERNET permission) and macOS (sandbox, no
network-client entitlement) release metrics captures ran
green in slice G CI (emulator capture + release-app probe
capture, PR #159) — emulator/runner evidence, not a
physical device. iOS text/caption/word-sticker burn-in uses
pre-rendered overlay PNGs (bundled iOS FFmpeg has no
drawtext; slice E, docs/SLICE_E_IOS_TEXT_HANG.md) with
complex-graph hang hardening; iOS simulator XCTest +
binary e2e ran green on the slice E merged head; real-device
e2e remains NOT RUN (docs/E2E_PROOF.md).

## Recount (2027-01-02, slices A-G landed)

All 102 blueprint-tally rows in the table below were counted
from this file at main `1d33eed1`: **DONE-wired 85 ·
PARTIAL 16 · MISSING 0 · EXCLUDED 1** (102 total).
Counts unchanged from the slices A-D recount at
`71b4edff`: slices E/F/G advanced rows 1.9/2.7/3.8/3.11/
4.2/4.3/4.4/4.5/6.2/7.2/7.3/8.5/8.9/9.5/9.7 within
PARTIAL (named gaps narrowed, none closed to DONE-wired).
Supersedes the slice-17 recount (78/20/0/4) and the
post-beauty recount (77/24/0/1, 88.1%).

**Code-complete percentage, with basis:** denominator =
102 tally rows minus 1 EXCLUDED = **101 in-scope code
rows**. PARTIAL counts as one half. (85 DONE + 16/2
PARTIAL) / 101 = 93/101 = **92.1% code-complete** on
host/CI/emulator/simulator evidence. Strict DONE-only
floor: 85/101 = **84.2%**. No in-scope row is MISSING.

**Device/store split (separate, never blended):**
real-device proof **0 of 9 device classes** run; signed
builds, notarization, store submission and beta **not
done** (configs/drafts/validator only, owner go-ahead
required). Device/store proof is therefore **0% proven**;
92.1% must never be quoted as overall/product completion.

PARTIAL rows (16): 1.9 preview=export, 2.7 transitions,
3.8 body effects, 3.11 transitions pack depth, 4.2/4.3/
4.4/4.5 beauty, 6.2 music library, 7.2 denoise/grain,
7.3 advanced grade, 8.5 larger/downloadable packs,
8.9 photo beauty, 9.4 crash reporting, 9.5 universal
macOS bundle (arm64-only since slice 18), 9.7 app-binary
e2e. EXCLUDED (1): 7.4 effected live-video native
compositor (seam only). Named gaps per row below.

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
- **PARTIAL** — wired, with a named depth/parity/platform gap
  (see recount table).
- **EXCLUDED** — owner/architecture gate outside the code
  slices (AI, beauty model approval + application, device/
  store/signing/beta proof, native-speaker review, 10,000+
  templates, effected native compositor, Windows/Linux
  decoder texture). Listed so nothing is silently dropped;
  excluded from the code-complete denominator.
- **NOT RUN / not done** — not executed, not bundled, or absent.
  Nothing in this state may be claimed as working.

## Platforms and engines

| Area | State | Truth |
|---|---|---|
| Android app + bundled LGPL FFmpeg (arm64-v8a) | Wired | FFmpeg/ffprobe staged in APK, gallery/Files picker import (copy to app-private), MediaStore Movies/TongCut publish, `h264_mediacodec` export. Proven: CI packaging contents + x86_64 emulator (API 34) launch/ffmpeg/MediaCodec synthetic export/publish + N6 emulator e2e edit→export. Real device NOT RUN; picker UI not automated |
| iOS app + bundled LGPL FFmpeg | Wired | Device-arm64 + sim-arm64 dynamic XCFrameworks, in-process fftools, `h264_videotoolbox` export, PHPicker/Files import (no Photos read permission), Photos add-only save, privacy manifests + licence notices in app. Proven: unsigned device packaging contents + simulator XCTest. Real iPhone/iPad NOT RUN; HEVC end-to-end NOT RUN (compiled/probe-recognised only); iPad layout NOT RUN; iOS release job stages XCFrameworks since #109 but the release workflow itself has NOT RUN |
| Linux desktop | Wired (CI-proven) | Bundled pinned LGPL FFmpeg inside the app bundle since N2 (resolver prefers bundled, fail-closed staging, CI verifies in-bundle binaries clean-env); host import→edit→preview→export proven with synthetic media incl. N6 pixel/audio asserts; Linux bundle headless launch smoke under Xvfb in CI. No real-desktop GUI / clean-machine run recorded |
| Windows | Wired (CI-proven) | Bundled LGPL FFmpeg (MSYS2 UCRT64, MF/D3D11VA + NVENC/QSV/AMF compiled in) staged beside `tongcut.exe`, in-bundle verify in CI; unsigned CI release build. No Windows app run/export on a real machine recorded; MF/NVENC/QSV/AMF hardware encode NOT PROVEN (GPU-less runner) |
| macOS | Wired (CI-proven) | Bundled FFmpeg in `Contents/Resources/ffmpeg` with pinned deps (libopenh264/kvazaar/libvpx/SVT-AV1/Opus/MP3/libass/dav1d/webp) since #109, in-bundle verify in CI; unsigned CI release build; universal arm64+x86_64 bundle built + arch-asserted in CI since slice 15 (only host-arch slice executes; docs/PACKAGING_CI_DEPTH.md). No macOS run on a real Mac; sandboxed-app helper spawn NOT RUN; Developer ID/notarization NOT RUN |
| Encoder ladder | Wired (probe-gated) | LGPL-clean FFmpeg only (no libx264/libx265 in bundled builds); availability by trial encode, never by listing. H.264 hardware-first with OpenH264 fallback; H.265 Kvazaar software fallback; VP9/AV1 software paths. Device hardware encode NOT PROVEN — see native/ffmpeg/ENCODER_MATRIX.md |
| Signed builds / stores / beta | NOT RUN | No signed production build on any platform, no store submission, no beta distributed, `release-builds.yml` dispatch-only and never run as a release build. Configs and listing drafts only — see docs/RELEASE_CHECKLIST.md |

## Home, drafts, templates, photo

| Area | State | Truth |
|---|---|---|
| Drafts | Wired | Real `.tongcut` drafts: atomic save, rename/duplicate/delete, corrupt drafts surfaced with parse error, debounced autosave + crash-recovery banner. Mobile drafts root is app-support storage since M2 (Android filesDir/drafts, iOS Library/Application Support/drafts; no temp fallback, resolution failure is an honest error). Device persistence NOT RUN |
| Templates | Wired | Templates screen over the own asset pack (72 templates incl. wedding/Punjabi/business/reel + worldwide travel/sport/food/education/music/nature/family/fashion/technology/celebration/portrait/kids/pets/automotive/home/health/news, search + category facet filter over a virtualised grid, bundled byte-identical, drift-tested); instantiating a template creates a real saved draft recording filter/transition/text-style ids. Media-slot flow wired (slice 7): fill/replace/trim/clear per slot from bin/file/picker, undoable, template grade+transition apply on first fill, empty slots refuse export by name — docs/TEMPLATE_SLOTS_PHOTO.md. Save-own-template + export/import file wired (#114), native share sheet Android/iOS/macOS + Windows/Linux folder fallback wired (device share NOT RUN) — docs/MUSIC_TEMPLATES.md, docs/SHARE_MUSIC_LOOP.md |
| Photo editor | Wired | Crop/rotate/flip/filter+strength/beauty strengths/text+sticker records/collage math, session save/reload, preview. Photo export renders PNG (4096px cap, temp+rename) and publishes to gallery/Photos/desktop exports, with beauty/gamma-hue warnings. Photo beauty is recorded, not rendered; own SVG shape stickers drawn in preview + PNG export; background blur wired (blurred cover-fill behind sharp fitted photo, preview = export, slice 7 — docs/TEMPLATE_SLOTS_PHOTO.md). Real device NOT RUN |
| Settings | Wired | Real Settings screen: EN/PA/HI language, export defaults (format+tier preselected in export dialog), proxy-editing + autosave toggles (wired), storage sizes + cache clear, large-text respect, privacy, about/version/licences; persisted merged with language in one settings file. Device persistence/large-text/screen-reader NOT RUN — docs/SETTINGS.md |
| Crash reporting (opt-in) + perf gates | Wired (host) | Crash capture OFF by default; when on, Flutter/platform/zone errors save to a redacted bounded local log (max 10, ≤32 KiB, paths/media names/emails removed), next-launch notice, view/share/delete in Settings → Privacy. NO upload endpoint — share only by explicit tap. Host perf harness: 10 synthetic workloads (500-clip split/trim/undo/serialize, preview resolve, grade bake, export planner, sticker raster, catalog, shell first-frame pump), median-of-N vs committed baseline, CI gate fails only >2x + 5ms, JSON artifact. Device crash flow, device fps/export time: NOT RUN — docs/CRASH_REPORTING.md, docs/PERF_GATES.md |
| Localisation EN/PA/HI | Wired (full catalog) | 1,927 English source templates (slice D audit; 1,920 in slice D + 7 slices A/B/C additions) each with Punjabi (Gurmukhi) + Hindi (Devanagari) in `tongcut_l10n`, every UI literal resolves via context.t, missing entry renders an honest marker (never silent English), source-coverage scan test. Native-speaker review NOT RUN (EXCLUDED); screen-reader traversal in PA/HI NOT RUN |

## Editor tools (all 9 wired; depth gaps listed)

| Tool | Wired in app | Model-only / not done |
|---|---|---|
| Edit / timeline | Split at playhead, trim handles (+ ripple-trim toggle), drag reorder, magnet snapping, zoom, scrub, undo/redo, autosave drafts; keyframes (position/scale/rotation/opacity/volume + effect parameters blur/denoise/brightness/contrast/saturation/effect opacity, graph, easings; preview via labelled FFmpeg graph still, blur/denoise intermediate frames are a labelled blend), speed presets + 5-point custom curves with ripple over the full 0.1x-100x log-slider range, variable-speed audio segmented atempo (sync exact at slice boundaries), xfade-equivalent transitions, PiP overlay transform (N4b/N4d); ripple delete, duplicate (ripple insert), replace media keeping timing/effects (wrong-kind/too-short/missing refused), freeze frame at playhead (held frame, silent audio), reverse (chunked `reverse`/`areverse` export, bounded memory, variable curve + reverse in playback order, labelled still preview), markers add/name/jump/delete with ruler ticks following ripple delete/trim/duplicate and speed ripple — all undoable, timeline toolbar + Clip sheet (#121, docs/TIMELINE_COMPLETENESS.md) | Markers follow ripple on the edited track (reorder repack does not remap markers); device NOT RUN — docs/KEYFRAME_DEPTH.md |
| Filters / colour | Filter presets + own pack filters (72, applied via shared grade with `packFilterId` recorded) + Adjust (12 sliders) / 6-band HSL / master+R/G/B curves / bundled + imported `.cube` LUTs, in shared graph + export; full grade live in shader (HSL/curves/wheels/LUT baked lattice, vignette/sharpen/grain uniforms; preview parity I, docs/PREVIEW_PARITY.md) | Pack-filter grade mapping approximates hue via temperature/tint (labelled); shader grade vs FFmpeg export close, not pixel-identical (extreme HSL measured mean 24.3/255, labelled) |
| Audio | Add from bin, volume/fades (linear/smooth curves, crossfade-into-next), mute/solo, preview-audio mix synced to playhead (M1), 3-band EQ, noise reduction, voice presets, voice/music ducking, voiceover recording code (Android/iOS/macOS native + Windows waveIn + Linux ALSA runners, honest refusal without device/ALSA), own-music auto-loop to timeline end + beat-grid trim from recorded/set/detected BPM, own SFX library (72 synthesised effects, licence records, category browser), manual beat markers + classic-DSP beat detection (no AI, low-confidence refused) — one preview=export compiler (N4e); timeline waveform peaks (FFmpeg PCM decode, hash-cached, generating state labelled), loudness normalisation per clip + project (loudnorm measure -> exact measured gain, preview=export), extract audio to track/WAV file (#123, docs/AUDIO_DEPTH2.md) | SFX/music depth is 72 SFX / 48 loops (pack 1.6.0), still below premium-library scale. Real microphone capture + device waveform/loudness/extract NOT RUN |
| Text | Text clips: bundled OFL fonts incl. Gurmukhi/Devanagari, bold, box, size, position, colour, duration; drawn in preview at export position, burned via drawtext (iOS: pre-rendered overlay PNG, slice E); caption style presets add stroke/shadow/box/anchors; 36 own pack text styles apply in the Text sheet and record `textStyleId`; text animation in/out/loop presets + lyrics highlight over manual captions wired preview=export (docs/TEXT_ANIMATION_LYRICS.md); per-property stroke/shadow/glow/background (slice 6) | Word-level karaoke timing not wired; device NOT RUN |
| Stickers | Own word/symbol glyph catalogue + 48 pack word stickers (glyph-verified in bundled fonts), size/duration, media-less drawtext in export (iOS: pre-rendered overlay PNG, slice E); 60 own SVG shape stickers rendered in Stickers sheet + editor/photo preview, composited into video export (in-app rasterised PNG + FFmpeg overlay) and drawn in photo PNG export; 20 own animated stickers (declarative keyframed format, live sheet previews, playhead preview, per-frame raster sequence overlay in export, loop/ping-pong/once, missing asset refuses export — docs/ANIMATED_STICKERS.md); device NOT RUN |
| Effects | Per-clip blur/denoise + timed effect-range clips composited in export; masks (circle/rect/linear/custom polygon/brush cutout, feather), chroma key, blend modes, PiP, stabilization (`deshake`), optical-flow slow-mo (`minterpolate`), point/object motion tracking + layer attach (classic-CV NCC, no AI; overlay/text/sticker, follow scale/rotation, manual correction, low-confidence flagged) per-clip in export (N4d + slice 4, docs/TRACKING_CUTOUT.md); base mask/chroma + green despill, per-clip blur/denoise (labelled bilateral approximation) and range blur/preset/denoise apply in shader preview with measured parity (docs/PREVIEW_PARITY.md); range/adjustment grade the whole stage incl. overlay/text via whole-frame pass where Impeller runs, else base frame labelled; layer animation in/out/combo (own presets, every layer type: base/overlay via sampled motion node, text/shape via expressions, audio volume envelope, effect/adjustment strength envelope) + video (14) / body (8) / photo (8) effect libraries, stackable per clip or as timed ranges, preview=export (docs/LAYER_ANIMATION_EFFECTS.md) | Body effects are classic-CV edge/glow/trail (no segmentation model, AI skipped); blue despill / despill expand and library stacks preview as labelled FFmpeg graph still; overlay blend/PiP/stabilize/library outlined in preview, export-applied; polygon/brush masks preview via labelled FFmpeg graph still (identical geq alpha); tracking rotation not estimated by NCC (follow-rotation = corrected/point-pair tracks; drawtext follow-rotation refused); rotation presets refused on drawtext layers; real-footage tracking + device NOT RUN |
| Captions | Manual caption clips; SRT + WebVTT import (path/picker/paste, strict line-named rejection) + SRT/WebVTT export (ids/speakers/style block kept); 7 style presets in preview + drawtext export (iOS pre-rendered overlay, slice E; N4c, docs/AUDIO_DEPTH2.md) | Per-cue styling wired (slice 6: size/colour/bold/font/alignment/position + decoration per cue). Auto captions are AI: skipped (EXCLUDED) |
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
| Export dialog | Wired (broad) | MP4·H.264/H.265, MOV·H.264/H.265, WebM·VP9, MP4·AV1, GIF, MP3/WAV audio-only; 720p/1080p/2K/4K, fps 24–60, MP3 bitrate, size estimate, live encoder-probe capability verdict with refused presets disabled + reason; progress/cancel, temp→final, gallery/Photos publish on mobile (N5a); Share button shares the completed file via native sheet (Android/iOS/macOS/Windows WinRT since slice 15) or honest folder+clipboard fallback (Linux, no portal share interface), device NOT RUN. Batch export (tick-box presets, sequential background queue from a project snapshot, per-item capability refusal reported), background export with progress/pause/resume/cancel/retry (running-encoder SIGSTOP pause on desktop/Android; iOS in-process + Windows running-pause refused honestly, queued jobs holdable everywhere; Android foreground-service keeper, iOS grace assertion only, desktop while-app-open), and cover/thumbnail PNG/JPEG export from the exact export graph at a chosen instant — docs/EXPORT_QUEUE.md; real-device background behaviour NOT RUN; audio-only still composites then sinks the video graph |
| E2E proof | Wired in CI | N6 host proof (pixel/audio asserts, fails instead of skipping in CI) + Android-emulator app-binary edit→export + Linux bundle headless launch smoke + slice 15 launch/first-frame smoke of macOS .app, Windows exe and iOS simulator Runner.app in CI. Edit/export proof from iOS-sim/macOS/Windows binaries NOT RUN (launch only); emulator/simulator/Xvfb are not device evidence |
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
| Own asset pack 1.6.0 | Wired | 528 own/generated assets (72 templates, 72 transitions, 80 filters, 128 stickers, 36 text styles, 48 music loops, 72 SFX, 20 LUTs; 12,500,521 asset bytes) with per-asset licence manifest (SHA-256, MIT, no UNKNOWN; earlier records byte-unchanged). 528/528 bundled byte-identical into the app and drift-tested; every category applies in UI through preview=export paths. Shape SVGs render in preview + export (in-app rasterised PNG overlay); shaped-transition preview blends generically (export exact xfade) — docs/ASSET_PACK.md |
| Font pack | Wired | Bundled OFL fonts (Noto Sans/Gurmukhi/Devanagari + Bebas Neue, licences in-app) used by text/sticker/caption rendering and drawtext |
| Larger/premium packs, user templates | Partial | Save-own-template + export/import/share file wired (#114/#116, device NOT RUN); downloadable packs wired as user-picked local `.tongcut-pack.json` import in Settings (fail-closed validation, version rules, merged catalogues, uninstall; slice D 10,000-asset import cap + LibraryIndex search/facets/pagination architecture; no store/server/account — a pack file is downloaded/copied by the user); 10,000+ template catalogue remains owner-later backlog, not bundled |

## Blueprint tally recount — all 102 rows (2027-01-01)

States: DONE-wired / PARTIAL (named gap) / MISSING (none) /
EXCLUDED (gate outside code slices). Evidence is host/CI
only; DONE-wired never implies real-device proof.

| # | Blueprint item | State | Evidence / named gap |
|---|---|---|---|
| 1.1 | PRs/archive tags/old issues/slice branches | DONE-wired | S0 #42; 33 archive tags, 26 old issues closed, no branches deleted |
| 1.2 | Flutter monorepo, 5 platforms | DONE-wired | apps/tongcut/{android,ios,windows,macos,linux}; 14 workflows in .github/workflows/ |
| 1.3 | tongcut_core model | DONE-wired | packages/tongcut_core/; core 96/96, 545 assertions (slice 11/15 record) |
| 1.4 | .tongcut format/migrations/autosave/recovery | DONE-wired | home/draft_store.dart; debounced autosave + recovery banner |
| 1.5 | Media copy-vs-link + relink | DONE-wired | Slice 11 + slice B: link/copy choice everywhere incl. mobile picker (Android persistable content:// grant + staged working copy; iOS Files bookmark, Photos copy labelled), identity, relink one/all RECURSIVE folder scan (cap/depth stated), accept-changed (docs/PROJECT_MEDIA_DEPTH.md). Real-device picker/bookmark proof NOT RUN |
| 1.6 | Undo/redo command pattern | DONE-wired | Core commands; tool sheets write undoable commands |
| 1.7 | FFmpeg pinned LGPL + checksums + notices | DONE-wired | native/ffmpeg/, DEPS_PIN.txt 17 deps SHA-256 pinned, in-bundle CI verify |
| 1.8 | Encoder ladder probe-gated, no GPL | DONE-wired | Trial-encode availability; refused presets disabled with reason. Real-GPU HW encode = EXCLUDED device layer |
| 1.9 | Preview = export, one render graph | PARTIAL | One graph/hash; shader carries grade (exact HSL + slice F combined-grade fix)/canvas/motion/blur/mask incl. polygon/brush baked alpha (slice F)/chroma despill/range/vignette/sharpen/grain (docs/PREVIEW_PARITY.md). Still cache removes redundant extraction. Gaps: effected live-video still-based (7.4 EXCLUDED), library stacks labelled graph still |
| 1.10 | Proxy editing, export original | DONE-wired | #111 generated hash-keyed proxies, progress/cancel, export-original guard. Low-end smoothness = EXCLUDED device |
| 1.11 | Export queue background/progress/cancel/pause-resume | DONE-wired | Slice 1 + slice B: queue PERSISTED across restarts/editor exit (manifest beside drafts; queued auto-resume, interrupted running held + re-encode), pause/resume every platform (SIGSTOP POSIX/Android, Windows thread suspension, iOS checkpoint-restart labelled), batch, cover (docs/EXPORT_QUEUE.md). One encode at a time; device background proof NOT RUN |
| 1.12 | AI hooks + effect plugin API | DONE-wired | AiProvider, caption track, chroma slot; slice 11 declarative effect plugin API v1.0 + own sample plugin preview=export (docs/EFFECT_PLUGIN_API.md). AI features themselves EXCLUDED |
| 1.13 | Design system + responsive shell | DONE-wired | design/tokens.dart TcLayout {phone, tablet, desktop} |
| 1.14 | Desktop input shortcuts/drag-drop/menus/inspector | DONE-wired | Slice 8 PR #134 (docs/DESKTOP_TABLET_INPUT.md): shortcut catalogue, native macOS + in-app menus, OS file drag-drop all 5 platforms, bin drag to lanes, media-bin + inspector panels. Real hardware/OS drag-drop = EXCLUDED device proof |
| 1.15 | Tablet side panels + stylus/Pencil | DONE-wired | Slice 8: tabbed Tools/Media/Inspect side panel, stylus hover line, light-pressure fine trim, palm rejection, barrel-button actions. Tilt read but drives no edit; real Pencil/S Pen = EXCLUDED device proof |
| 1.16 | Third-party licence records | DONE-wired | In-app notices; asset manifest SHA-256 per asset; OFL font licences |
| 2.1 | Multi-track timeline (7 track types) | DONE-wired | TrackType all 7; timeline/timeline_widget.dart |
| 2.2 | Split/trim/ripple-trim/reorder/snapping/zoom/scrub | DONE-wired | S6 #71, I1 #79, #121 |
| 2.3 | Ripple delete/duplicate/replace clip | DONE-wired | #121 docs/TIMELINE_COMPLETENESS.md |
| 2.4 | Freeze frame, reverse | DONE-wired | Slice 5: chunked reverse (<=2s chunks, cap 64, no whole-clip buffer), variable-curve+reverse in playback order |
| 2.5 | Speed 0.1x-100x + curves | DONE-wired | Slice 5: log sliders full 0.1x-100x, 5-point custom curve, segmented atempo audio sync exact at slice boundaries |
| 2.6 | Optical-flow slow-mo | DONE-wired | minterpolate per-clip export; preview outlined/labelled, not live |
| 2.7 | Transitions library | PARTIAL | 40 own transitions (pack 1.4.0), xfade export exact. Slice F: distance exact threshold + slice exact 10-strip coverage (both 0.000/255 alpha), fadeblack table 0.189, wipe/squeeze/slide/dissolve exact, radial refit 1.266, diag worst 6.286 (xfade parity tool, all primitives budgeted). Gaps: within-strip/pixelize sampling phase, fadegrays outgoing desat, outgoing squeeze/zoom re-sampling |
| 2.8 | Keyframes every property + graphs | DONE-wired | Slice 5 effect-parameter keyframes (blur/denoise/brightness/contrast/saturation/effect opacity) + position/scale/rotation/opacity/volume, graph, easings; blur/denoise intermediate frames labelled blend |
| 2.9 | Canvas ratios incl. custom | DONE-wired | #118 editor/canvas_sheet.dart |
| 2.10 | Crop/rotate/flip/zoom-pan | DONE-wired | #118 host pixel proof |
| 2.11 | Markers add/name/jump/delete | DONE-wired | Slice 5 markers follow ripple delete/trim/duplicate + speed ripple. Caveat: reorder repack does not remap markers |
| 2.12 | Autosave + drafts rename/duplicate/delete | DONE-wired | L2 #91, M2 #94 |
| 2.13 | Import + media bin + thumbnails/waveform | DONE-wired | tongcut_media; waveform peaks #123 |
| 3.1 | Filters library | DONE-wired | 48 own pack filters via shared grade; hue approximated via temperature/tint (labelled) |
| 3.2 | Adjustment 12 sliders | DONE-wired | N4a #97; vignette/sharpen/grain shader-carried (slice 9) |
| 3.3 | HSL 6-band, curves master+R/G/B | DONE-wired | editor/colour_sheet.dart; live shader grade slice 9 |
| 3.4 | Colour wheels lift/gamma/gain | DONE-wired | #125 + slice 9 baked-lattice live shader grade |
| 3.5 | LUT .cube import + own LUTs | DONE-wired | 12 own LUTs (pack 1.4.0) + validated import |
| 3.6 | Adjustment layers | DONE-wired | #125 + slice 9 whole-frame pass grades overlay/text where Impeller runs, else base frame labelled |
| 3.7 | Video effects library | DONE-wired | Slice 2: 14 own video effects, stackable per clip/timed range, preview=export (docs/LAYER_ANIMATION_EFFECTS.md); overlay stacks outlined, temporal effects first-frame still labelled |
| 3.8 | Body effects library | PARTIAL | Slice 2 + G: 16 own body effects, classic-CV edge/glow/trail + frame-difference motion glow/silhouette, rim light, contour lines, centre-weighted backdrop blur/colour centre (geq+maskedmerge), chroma pop, strobe trail; host FFmpeg pixel proof (motion lights movement not stills, centre sharper than corner). Gap: no body segmentation mask (no model; AI skipped), follows edges/motion/frame-centre not a body mask, labelled in sheet + preset descriptions |
| 3.9 | Photo effects library | DONE-wired | Slice 2 own 8 photo effects on timeline clips + slice B photo-mode screen: stack + per-effect strength in session JSON, preview=export matrices/overlays (faded/halftone/cross labelled approximations), unknown id fails closed |
| 3.10 | Animation in/out/combo every layer | DONE-wired | Slice 2: in 11/out 11/combo 9 own presets every layer type; rotation refused on drawtext, visual-only disabled on audio (labelled) |
| 3.11 | Transitions pack depth | PARTIAL | 72 own transitions (pack 1.6.0, slice G) + downloadable local packs. Gap: still below premium library scale; shaped-transition preview generic/labelled (export exact); 10,000+ templates EXCLUDED owner-later |
| 4.1 | Beauty panel presets/28 sliders/before-after | DONE-wired | K3 #88 beauty/beauty_panel.dart; per-clip save undoable (UI+model) |
| 4.2 | Beauty pipeline math | PARTIAL | Synthetic fixture proof + slice C GPU beauty shader (preview approximation, drift-tested uniforms, labelled CPU fallback) + slice G: anchor-geometry plausibility gate, low-light/overexposed adaptive makeup/reshape strength (labelled), multi-face temporal landmark smoothing in export pre-render; synthetic multi-face/low-light/fps harness extended. GPU shader + real face on a physical device NOT RUN |
| 4.3 | Beauty applied to real clip preview+export | PARTIAL | Slice 18 (owner approval 2026-12-29): MediaPipe Face Landmarker bundled (SHA-256 verified), panel preview on real clip frame, export frame pre-render (3600-frame cap/clip labelled), no-face frames unchanged+counted, detector-unavailable labelled saved-not-applied. Slice C: no-face/multi-face/low-light labelled, face cap/dedupe. Slice G: geometry gate, lighting judged on largest face, adaptive strength, temporal smoothing. Gap: real-face/device proof NOT RUN, body reshape not rendered |
| 4.4 | Photo-mode beauty rendered | PARTIAL | Slice 18: photo preview + PNG export render beauty on-device (incl. collage cells), no-face/unavailable/low-light labelled warnings; slice G geometry/adaptive-strength path shared with clip beauty. Gap: real-face/device proof NOT RUN |
| 4.5 | Beauty on-device/no upload/real-time | PARTIAL | On-device, no upload; metrics block/disclose (Windows CI capture showed external connection, block not proven, disclosed; slice C). Slice G: macOS/Android release metrics-capture CI (release manifest/entitlements + packet capture around real-detector harness, pcap checker self-tested) — capture result only once that workflow runs green; until then macOS/Android release capture NOT RUN. FPS harness synthetic-host + emulator (multi-face/low-light lines added); real-device fps NOT RUN |
| 5.1 | Overlay/PiP/blend/opacity | DONE-wired | Compositing + blend/PiP export; preview outlined, export-applied |
| 5.2 | Masks linear/circle/rectangle + feather | DONE-wired | Base mask shader-carried |
| 5.3 | Custom-shape mask, manual brush cutout | DONE-wired | Slice 4 polygon mask + brush keep/erase, identical Dart/geq alpha; preview labelled graph still (docs/TRACKING_CUTOUT.md) |
| 5.4 | Chroma green/blue + spill suppression | DONE-wired | Slice A exact despill point formulas in shader (green/blue × expand; 400-colour grid mean ≤0.14/255; export-chain synthetic green 1.223, green+expand 1.182, blue 1.119, blue+expand 1.097/255). Unresolved spill type only stays graph still. Real-footage/device NOT RUN |
| 5.5 | Motion tracking + layer attach | DONE-wired | Slice 4 classic-CV NCC point/object tracking + attach, manual correction, low-confidence flagged. Caveat: rotation not estimated by NCC (follow-rotation = corrected/point-pair tracks; drawtext follow-rotation refused) |
| 5.6 | Stabilization | DONE-wired | deshake per-clip export, pixel proof. Real-footage quality = EXCLUDED device |
| 5.7 | Background blur/colour/image, frame/border | DONE-wired | #118 + slice 9 canvas blur/image live in shader; missing image labelled graph still |
| 5.8 | Text layers, own fonts incl. Gurmukhi | DONE-wired | OFL Noto Sans/Gurmukhi/Devanagari + Bebas; 24 own text styles (pack 1.4.0) |
| 5.9 | Text stroke/shadow/glow/background per-property | DONE-wired | Slice 6 TextDecoration model, preview+drawtext export (docs/TEXT_STYLE_DEPTH.md) |
| 5.10 | Text animation | DONE-wired | In/out/loop presets, preview+drawtext expressions, Indic conjunct-safe typewriter (docs/TEXT_ANIMATION_LYRICS.md) |
| 5.11 | Lyrics-style text | DONE-wired | Lyrics highlight over manual captions, preview+export share lyricsLinesFor |
| 5.12 | Stickers library | DONE-wired | 98 stickers pack 1.4.0: 36 word + 48 SVG shapes + 14 animated; shapes rasterised preview+export |
| 5.13 | Animated stickers | DONE-wired | Slice 12: own declarative format, 14 starters, live previews, per-frame raster overlay export, missing asset refuses (docs/ANIMATED_STICKERS.md). Not offered in photo editor (still) |
| 5.14 | Manual captions, SRT/WebVTT import/export | DONE-wired | Strict line-named rejection, byte round-trip SRT; WebVTT #123 |
| 5.15 | Caption styles | DONE-wired | 7 presets preview + drawtext |
| 5.16 | Per-cue caption styling | DONE-wired | Slice 6 per-cue size/colour/bold/font/alignment/position + decoration; track-preset applies preserve customized cues |
| 6.1 | Multi-track audio, mute/solo, waveform | DONE-wired | Waveform peaks hash-cached #123 |
| 6.2 | Music library | PARTIAL | 48 own loops with mood/beat metadata (pack 1.6.0, slice G), browser/preview/add/auto-loop/beat-trim. Gap: still below premium library scale |
| 6.3 | Sound effects library | DONE-wired | 48 own synthesised SFX, category browser, licence records (slices 3+16) |
| 6.4 | Voiceover recording | DONE-wired | Android/iOS/macOS native + Windows waveIn + Linux ALSA runners, honest refusal without device/ALSA. Real mic = EXCLUDED device proof |
| 6.5 | Volume keyframes, fades, crossfade-into-next | DONE-wired | M1 #92, N4e #101 |
| 6.6 | Ducking/noise reduction/voice effects/EQ | DONE-wired | One preview=export compiler editor/audio_fx.dart |
| 6.7 | Loudness normalization, audio extract | DONE-wired | #123 loudnorm measure->exact gain preview=export; extract to track/WAV |
| 6.8 | Beat markers / beat detection | DONE-wired | Slice 3 manual beat markers + classic-DSP detection (no AI, low-confidence refused) |
| 6.9 | Export formats/resolutions/fps/codecs/presets | DONE-wired | 720p-4K, 24-60fps, H.264/H.265/VP9/AV1, MP4/MOV/WebM/GIF/MP3/WAV, size estimate, capability verdict. Audio-only still composites then sinks video (inefficiency) |
| 6.10 | Batch export | DONE-wired | Slice 1 tick-box presets, sequential queue from snapshot, per-item refusal reported |
| 6.11 | Background export + queue/pause-resume | DONE-wired | As 1.11; Android foreground-service keeper, iOS grace assertion only (labelled), desktop while-app-open + persisted queue survives restart. Real-device background behaviour NOT RUN |
| 6.12 | Cover/thumbnail export | DONE-wired | Slice 1 PNG/JPEG from exact export graph at chosen instant |
| 6.13 | Share completed export | DONE-wired | Native sheet Android/iOS/macOS + Windows WinRT; Linux slice B: FileManager1.ShowItems (file selected) then xdg-portal OpenURI ask-chooser, folder+clipboard fallback stated (no Linux share sheet exists). Real destinations NOT RUN |
| 6.14 | Preview audio synced to playhead | DONE-wired | M1 #92 same mix rules as export |
| 7.1 | GPU shader preview | DONE-wired | Base + whole-frame shaders, measured parity synthetic frame mean <=3.91/255 budgeted cases, tolerance 4.0 (docs/PREVIEW_PARITY.md). Device GPU NOT RUN |
| 7.2 | Denoise/despill/grain/canvas-blur live shader | PARTIAL | Despill exact; slice F grain YUV-plane model (per-channel std delta 0.369/255 budgeted, pattern differs labelled); denoise bilateral refit 13x13 radius6 (parity s6/s10/s20 1.954/2.114/2.415; noisier frame 3.04/3.06/3.51). Gap: denoise labelled approximation, not nlmeans |
| 7.3 | Advanced grade live preview | PARTIAL | Curves/wheels/LUT baked 49^3 lattice (slice F); HSL exact huesaturation model. Slice F closed combined grade ~25 -> 2.505/255 budgeted (headroom + colorbalance highlight-weight tail + pl=1 grey branch modelled; no-HSL breakdown 2.163). Gap: lattice interpolation across grey discontinuity (bake mean 2.17, max 97.7 on extreme test grade) |
| 7.4 | Effected live-video native compositor | EXCLUDED | Slice 10 spike + tested capability/parity seam only (lib/preview/native_compositor.dart, effected=false); native GL/Metal compositor not implemented. Effected graphs use labelled still path |
| 7.5 | Decoder texture Android (identity) | DONE-wired | #106 MediaPlayer->SurfaceProducer, labelled fallback. Device playback EXCLUDED |
| 7.6 | Decoder texture iOS/macOS/desktop | DONE-wired | Slice 10 PR #136: iOS/macOS AVPlayerItemVideoOutput->CVPixelBuffer identity graphs. Windows/Linux decoder texture EXCLUDED (assessed, native plugin required, labelled still fallback) |
| 7.7 | Range-effect whole-frame preview | DONE-wired | Slice 9 whole-frame Impeller pass incl. overlay/text; base-only labelled where Impeller unsupported |
| 7.8 | Perf gates measured | DONE-wired | Slice 14 host harness 10 workloads, median vs committed baseline, CI gate >2x+5ms (docs/PERF_GATES.md). Device fps/export time EXCLUDED |
| 8.1 | Own templates + instantiate | DONE-wired | 40 templates worldwide categories (pack 1.4.0), real saved draft |
| 8.2 | Template media slots | DONE-wired | Slice 7 PR #133 fill/replace/trim/clear, undoable, empty slots refuse export by name (docs/TEMPLATE_SLOTS_PHOTO.md) |
| 8.3 | Save-own-template, export/import/share file | DONE-wired | #114/#116 sanitised snapshot, smuggled-path refusal |
| 8.4 | Offline packs + licence record | DONE-wired | Pack 1.4.0: 326 assets, 326/326 bundled byte-identical, drift-tested, generator --check PASS 326 |
| 8.5 | Larger/premium + downloadable packs | PARTIAL | Local .tongcut-pack.json import (fail-closed, merged catalogues, uninstall) scaled in slice D: 10,000-asset import cap under unchanged byte caps, LibraryIndex search/facets/pagination proven on synthetic 10k catalogue + 1,500-asset import, Templates search + virtualised grid, pack 1.6.0 = 528 own assets (slice G depth 3: +16 transitions, +16 music, +8 filters, +8 templates). Gaps: no store/server/account download exists; no 10k catalogue bundled; device search/import performance NOT RUN; 10,000+ templates EXCLUDED owner-later |
| 8.6 | Photo editor + PNG export/publish | DONE-wired | Crop/filter/text/stickers/session save, 4096px cap PNG |
| 8.7 | Photo collage | DONE-wired | Slice 7 multi-photo collage (9 max, 4 styles) real-image export, fail-closed missing photo; rotate/flip/blur single-photo only, collage export warns |
| 8.8 | Photo background blur | DONE-wired | Slice 7 blurred cover-fill behind sharp fitted photo, preview=export |
| 8.9 | Photo beauty rendered | PARTIAL | Slice 18 + slice C/G hardening, same as 4.4. Gap: real-face/device proof NOT RUN |
| 9.1 | Settings screen | DONE-wired | #110 + slice 11 import default + slice 14 crash privacy + slice 16 library packs |
| 9.2 | Punjabi/English/Hindi UI | DONE-wired | Full catalog: 1,927 EN source templates each PA+HI (slice D audit: placeholder multiplicity, digit/whitespace/?!/terminal-punctuation parity, PA/HI script-mix refusal, every bundled pack asset name + category localised), missing = honest marker, coverage scan test. Native-speaker review EXCLUDED / NOT RUN |
| 9.3 | Accessibility code | DONE-wired | Semantics/tooltips/headings/slider formatters, 48dp targets, AA contrast, large-text 2x + focus traversal tests, plus slice D automated semantics-tree traversal (home/editor/templates/settings/photo + PA home: every tappable node labelled, headings present) which found and fixed unlabelled add-clip/marker/switch nodes and the squeezed editor title heading (docs/ACCESSIBILITY.md). Device TalkBack/VoiceOver traversal EXCLUDED / NOT RUN |
| 9.4 | Crash reporting opt-in | PARTIAL | Slice 14 + slice C native capture (Android uncaught-exception, Linux/macOS/iOS signals+NSException, Windows SEH) under same OFF-by-default consent, redacted bounded local log, no upload (docs/CRASH_REPORTING.md). Gap: no symbolication/grouping backend, Android NDK signals not captured, device flow NOT RUN |
| 9.5 | Universal macOS arm64+x86_64 bundle | PARTIAL | Slice 15 both-arch deps+FFmpeg, lipo merge, verify-universal asserted every Mach-O both archs. Slice 18: mediapipe_vision has no macos/x64 library (hook throws), so the macOS app is arm64-only (ARCHS=arm64, verify-macos-arm64.sh fail-closed); Intel Macs unsupported from slice 18. Slice E: honest gate completed — beauty labelled unavailable on Intel (Abi-gated), release artifact + DMG named arm64, package-dmg.sh refuses non-arm64 apps. Intel fallback (universal app without beauty) would need a forked mediapipe hook; not done. FFmpeg bundle stays universal but x64 slice inert. Signing/notarization EXCLUDED |
| 9.6 | Linux pinned-deps source build | DONE-wired | Slice 15 build-deps-linux.sh from DEPS_PIN tarballs SHA-256 verified, no distro codec -dev packages. Documented exceptions: libva/libdrm host driver interface, glibc/libstdc++/GTK/X11 OS libraries; Windows MSYS2 packages remain recorded versions |
| 9.7 | App-binary e2e CI iOS-sim/macOS/Windows | PARTIAL | Slice 15 launch smokes + slice C app-binary edit/export e2e in CI for Linux bundle, Windows exe, macOS .app (probe-asserted, CI-green PR #152). iOS simulator binary edit/export NOT RUN as a gate: in-process complex-graph export hangs (documented docs/E2E_PROOF.md); simple transcode/progress/reuse XCTest-proven. Gap: CI runner/simulator only, real-device e2e NOT RUN |
| 9.8 | Golden tests + core coverage gate | DONE-wired | Golden pixel tests: 3 deterministic renders + slice D 9 full-screen goldens (home/editor/templates at phone 390x844, tablet 834x1112, desktop 1440x900; deterministic empty/default state, tolerance mean <=1.5/255 + bad pixels <=0.5%, CI golden job) + core coverage gate measured 90.76% (2003/2207 lines), floor 90.0%. Headless renders, not device screenshots; coverage gate not re-measured in slice D |
| 9.9 | Release configs + validator | DONE-wired | Signing/store/privacy/beta drafts + validator (660/0 at #109). Execution EXCLUDED |
| 9.10 | Windows/Linux native share + voiceover parity | DONE-wired | Voiceover Windows/Linux done (6.4); Windows native share slice 15; Linux share/reveal slice B as 6.13 (no share sheet exists on Linux; file-manager/portal wired + labelled) |

## EXCLUDED — explicitly not in the code-complete count

Nothing below is silently dropped; each item needs its named
gate before it becomes codeable or claimable:

- **AI features** (owner skip): auto captions/STT, TTS, AI
  background removal/cutout, auto reframe, AI generation/
  avatars, transcript editing, smart search, voice cloning,
  AI music. Hooks only (row 1.12).
- **Beauty real-face/device proof** (rows 4.3/4.4/8.9 now
  PARTIAL, slice 18): model bundled + wired; real-face accuracy,
  topology verification against live output, per-platform
  runtime/device runs and store privacy-label submission remain
  EXCLUDED until executed (docs/BEAUTY_MODEL_LICENCES.md).
- **Device/store/signing/beta proof**: real-device runs
  (0/9 classes), signed builds, notarization, store
  submission, beta, hardware encode/mic/share/decoder proof
  on hardware, screen-reader traversal on devices, device
  performance numbers. After code completion, per owner.
- **Native-speaker review** of EN/PA/HI strings.
- **10,000+ worldwide templates** (owner-later backlog; 40
  bundled today).
- **Effected native compositor** (row 7.4): spike + tested
  seam only; GL/Metal compositor over decoder texture not
  implemented.
- **Windows/Linux decoder texture** (row 7.6 remainder):
  assessed, native Media Foundation/D3D or GStreamer-VAAPI/GL
  plugin required; labelled still fallback stays.
- **Blue despill / despill-expand shader preview** (row 5.4):
  closed slice A (exact formulas, measured above); removed
  from remaining gaps, real-footage/device proof still
  EXCLUDED.


## Explicitly not claimed

- Any real-device run, on any platform (9/9 device classes
  NOT RUN in docs/DEVICE_MATRIX.md); performance gates
  (preview fps, 1080p/4K export time, peak memory, low-end
  proxy smoothness) unmeasured everywhere.
- Real microphone capture, real-face beauty, hardware encode
  on real GPUs, decoder-texture playback on hardware.
- Screen-reader traversal (TalkBack/VoiceOver/Narrator/Orca),
  large-text and touch-target behaviour on devices — code +
  host tests landed (slice 13), device traversal NOT RUN.
- Signed production builds, notarization, store submission,
  beta — configs/drafts only.
- AI features of any kind (skipped for now by owner decision),
  including auto captions.
- Anything from the legacy Android alpha: it is superseded and
  is not evidence for any row above.
