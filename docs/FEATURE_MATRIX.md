# TongCut feature matrix — cross-platform truth record

Updated 2026-12-26 against main `55974f38` (merge of PR #94 M2;
M1 #92 preview audio and M3 #93 design screenshots merged before
it). This replaces the legacy Android-alpha matrix (Media3/
ExoPlayer era), which described the superseded Kotlin alpha, not
the current product. The current product is the Flutter app in
`apps/tongcut` for Android, iPhone/iPad, Windows, Mac and Linux,
with own code and own assets only (CapCut-inspired UX, no CapCut
code or assets). AI features are skipped for now by owner
decision; hooks may exist, no AI feature is claimed.

Honest overall completion is **~44%** (2026-12-26 audit, range
42–46%) against the blueprint premium scope plus device/store
gates. All 19 blueprint slices S0–S18 are merged; that is
slice-count complete, not product complete. Exact evidence
tallies live in docs/STATUS.md; device evidence in
docs/DEVICE_MATRIX.md.

## How to read this file

- **Wired** — reachable in the app UI and consumed by preview
  and/or the export planner, proven only to the level stated
  (host tests, synthetic media, emulator, or simulator). Wired
  never implies real-device proof: **no real-device run has
  happened on any platform**.
- **Model-only** — package/model logic with tests, but not
  imported by `apps/tongcut/lib`, so a user cannot reach it.
- **NOT RUN / not done** — not executed, not bundled, or absent.
  Nothing in this state may be claimed as working.

The app depends only on `tongcut_core`, `tongcut_media`,
`tongcut_export`, `tongcut_render`, `tongcut_beauty` and
`tongcut_assets`. The packages `tongcut_colour`, `tongcut_motion`,
`tongcut_text`, `tongcut_track` and `tongcut_l10n` are model-only.

## Platforms and engines

| Area | State | Truth |
|---|---|---|
| Android app + bundled LGPL FFmpeg (arm64-v8a) | Wired | FFmpeg/ffprobe staged in APK, gallery/Files picker import (copy to app-private), MediaStore Movies/TongCut publish, `h264_mediacodec` export. Proven: CI packaging contents + x86_64 emulator (API 34) launch/ffmpeg/MediaCodec synthetic export/publish. Real device NOT RUN; picker UI not automated |
| iOS app + bundled LGPL FFmpeg | Wired | Device-arm64 + sim-arm64 dynamic XCFrameworks, in-process fftools, `h264_videotoolbox` export, PHPicker/Files import (no Photos read permission), Photos add-only save, privacy manifests + licence notices in app. Proven: unsigned device packaging contents + simulator XCTest. Real iPhone/iPad NOT RUN; HEVC end-to-end NOT RUN (compiled/probe-recognised only); iPad layout NOT RUN |
| Linux desktop | Wired (host-proven) | Import → edit → preview → FFmpeg export proven with synthetic media on the host (1280×720 ffprobe-verified, plus overlay/text/audio/sticker/caption/range-effect synthetic exports). Uses system FFmpeg or `TONGCUT_FFMPEG`; FFmpeg is **not bundled** into the Linux app. No real-desktop GUI run recorded |
| Windows | Build/probe only | CI unsigned release build; real MSYS2 UCRT64 LGPL FFmpeg 9.1 build in CI with encoder probe passed on the runner. FFmpeg **not bundled** into the app (gateway uses system PATH); no Windows app run/export recorded; MF/NVENC/QSV/AMF hardware encode NOT PROVEN |
| macOS | Build only | CI unsigned release build. FFmpeg **not bundled** into the macOS app (system PATH); no macOS run recorded |
| Encoder ladder | Wired (probe-gated) | LGPL-clean FFmpeg only (no libx264/libx265); availability by trial encode, never by listing. H.264 hardware-first with OpenH264 fallback; H.265 Kvazaar software fallback; VP9/AV1 software paths. Device hardware encode NOT PROVEN — see native/ffmpeg/ENCODER_MATRIX.md |
| Signed builds / stores / beta | NOT RUN | No signed production build on any platform, no store submission, no beta distributed. Configs and listing drafts only — see docs/RELEASE_CHECKLIST.md |

## Home, drafts, templates, photo

| Area | State | Truth |
|---|---|---|
| Drafts | Wired | Real `.tongcut` drafts: atomic save, rename/duplicate/delete, corrupt drafts surfaced with parse error, debounced autosave + crash-recovery banner. Mobile drafts root is app-support storage since M2 (Android filesDir/drafts, iOS Library/Application Support/drafts; no temp fallback, resolution failure is an honest error). Device persistence NOT RUN |
| Templates | Wired (starter depth) | Templates screen over the own K4 starter pack (8 templates + 12 filters bundled byte-identical, drift-tested); instantiating a template creates a real saved draft. Placeholder slots only; save-own-template/share NOT RUN |
| Photo editor | Wired | Crop/rotate/flip/filter+strength/beauty strengths/text+sticker records/collage math, session save/reload, preview. Photo export wired in M2: renders PNG (4096px cap, temp+rename) and publishes to gallery/Photos/desktop exports, with beauty/sticker/gamma-hue warnings. Photo beauty is recorded, not rendered; sticker artwork not drawn; background blur absent. Real device NOT RUN |
| Settings | Not done | Honest placeholder screen; no settings UI yet |
| Localisation EN/PA/HI | Model-only | `tongcut_l10n` catalogue (82 keys × 3) tested in isolation; not wired into the UI (no locale delegates in `main.dart`); native-speaker review NOT RUN |

## Editor tools (all 9 wired; depth is the gap)

| Tool | Wired in app | Model-only / not done |
|---|---|---|
| Edit / timeline | Split at playhead, trim handles, drag reorder, magnet snapping, zoom, scrub, undo/redo, autosave drafts | Ripple delete, duplicate, replace clip, freeze/reverse/speed UI, markers, keyframe UI/graphs, transitions UI, overlay/PiP add UI — absent (`tongcut_motion`/`tongcut_track` model-only) |
| Filters | Filter preset sheet on the selected clip, same render graph as export | Adjustment sliders, HSL, curves, colour wheels, LUT import/apply UI — `tongcut_colour` model-only |
| Audio | Add from media bin, clip volume, fade in/out, track mute/solo, preview-audio mix playback synced to playhead (M1, rendered mix; native players CI-compile only, device playback NOT RUN) | Voiceover recording, ducking, EQ, noise reduction, voice effects, loudness, beat markers, waveform UI, audio extract — none wired |
| Text | Text clips: bundled OFL fonts incl. Gurmukhi/Devanagari, bold, box, size, position, colour, duration; drawn in preview at export position, burned via drawtext | Stroke/shadow/glow, text animation, styles/presets UI, lyrics mode — `tongcut_text` model-only |
| Stickers | Own word/symbol glyph catalogue (bundled-font glyphs), size/duration, media-less drawtext in export | K4 sticker artwork (24 SVGs) not bundled/rendered in app; no sticker pack browser |
| Effects | Per-clip blur/denoise sliders + timed effect-range clips (gblur/nlmeans/colour preset) composited in export | Video/body/photo effect libraries, animation in/out/combo, masks, chroma key, blend modes UI — none; range effects not applied in shader preview (labelled in UI) |
| Captions | Manual caption clips add/edit at playhead, burned in export | SRT/WebVTT import/export UI and caption styles — package model only. Auto captions are AI: skipped |
| Beauty | Panel: presets, 28 sliders, swatches, before/after hold+split, per-clip settings saved undoable | Preview is a labelled synthetic CPU face, not the user's clip; export warns "saved but not applied"; no landmark model bundled (see Beauty below) |
| Canvas | 9:16 / 16:9 / 1:1 / 4:5 ratio chips | Original + custom ratio, crop/rotate/flip/zoom-pan UI, background blur/colour/image, frame/border — absent |

## Preview and export

| Area | State | Truth |
|---|---|---|
| GPU shader preview | Wired (headless-proven) | One fragment shader driven by uniforms from the same render graph export uses; compiles/paints headless in widget tests; CPU-reference fallback labelled; explicit unsupported panel. Frame source is an FFmpeg-extracted still PNG at the playhead — **no decoder-texture/video-texture source**, so playback preview is playhead + rendered audio mix over stills, not live video. Blur/denoise and effect-range clips are shader-unsupported (export-only, labelled). Real GPU/device frame, preview fps, thermal: NOT RUN |
| Preview/export parity | Measured on host only | CPU-reference vs FFmpeg: colour-only mean abs diff ~1.0/255, full graph ~6.3–6.6/255. No device GPU frame vs export parity anywhere |
| Export dialog | Wired (narrow) | Resolution tier chips (720p default), capability check against the real encoder probe, progress/cancel, temp→final, gallery/Photos publish on mobile. Only H.264/AAC MP4 is selectable; 2K/4K, fps 24–60, MOV/GIF/MP3/WAV, H.265, bitrate exist in the preset model only; audio-only export not wired; no batch, background, or cover export |
| Proxy editing | Model-only | Policy/args/guard + synthetic 4K host proof done; proxy UI toggle, on-device generation and low-end smoothness NOT RUN |

## Beauty

Model-only + synthetic, end to end — the single largest
premium-feature gap. Pipeline math is proven on a synthetic
468-point fixture; the panel UI drives a labelled synthetic CPU
face; the MediaPipe Face Landmarker adapter is fail-closed with a
licence record (Apache-2.0 code+weights, 478→468 conversion,
synthetic fixture proof). **No landmark model is bundled**;
owner approval for bundling plus platform floors (Android
API 28+, macOS 14+ Apple Silicon; Intel/older-Android gating) is
still pending per docs/BEAUTY_MODEL_LICENCES.md. Beauty is not
applied to real clips, photo, or export. Real face, GPU beauty
shader compile/run, real-time fps, preview=export beauty parity:
all NOT RUN.

## Assets

| Area | State | Truth |
|---|---|---|
| K4 starter pack | Wired in part | 64 own/generated assets (8 templates, 12 transitions, 12 filters, 24 stickers, 4 music loops, 4 LUTs; 801,622 bytes) with per-asset licence manifest (SHA-256, MIT, no UNKNOWN). Only templates+filters JSON and fonts are bundled into the app; transitions/music/LUTs/sticker artwork exist in `assets/starter/` with no app browser/apply UI |
| Font pack | Wired | Bundled OFL fonts (Noto Sans/Gurmukhi/Devanagari + Bebas Neue, licences in-app) used by text/sticker/caption rendering and drawtext |
| Larger/premium packs, user templates | Not done | No pack beyond the starter; no user save/share; licence record needed for anything beyond the starter pack |

## Explicitly not claimed

- Any real-device run, on any platform (9/9 device classes
  NOT RUN in docs/DEVICE_MATRIX.md); performance gates
  (preview fps, 1080p/4K export time, peak memory, low-end
  proxy smoothness) unmeasured everywhere.
- Screen-reader traversal (TalkBack/VoiceOver/Narrator/Orca),
  large-text and touch-target behaviour on devices — checklist
  only.
- Signed production builds, notarization, store submission,
  beta — configs/drafts only.
- AI features of any kind (skipped for now by owner decision),
  including auto captions.
- Anything from the legacy Android alpha: it is superseded and
  is not evidence for any row above.
