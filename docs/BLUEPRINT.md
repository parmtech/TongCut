# TongCut Cross-Platform Blueprint

**Owner:** Ramanpreet · **Date:** 25 December 2026 · **Status:** Approved direction; execution tracked in docs/STATUS.md + docs/FEATURE_MATRIX.md (slice-17 recount 2026-12-29)
**Platforms:** Android, iPhone/iOS (incl. iPad), Windows, macOS, Linux — one app, one project format
**Goal:** Apni premium video editor app — CapCut-style UX ton inspired, par apna code, apne assets, apni branding. CapCut da koi code, asset, template, font, music, effect ya trademark copy nahi. AI features haje SKIP — architecture vich hooks rakhe jaange, baad vich integrate hovega. Baaki sab premium-level.

> **Execution status (2026-12-29, slice 17):** this blueprint is
> the approved direction, not a status claim. Current truth is
> docs/STATUS.md and docs/FEATURE_MATRIX.md: all 102
> blueprint-tally rows re-audited — DONE-wired 78, PARTIAL 20,
> MISSING 0, EXCLUDED 4; code-complete 89.8% on the stated
> basis (98 in-scope rows, PARTIAL = half), device/store proof
> 0% proven (0/9 device classes, no signed/store/beta build).
> AI remains skipped (hooks only), beauty application remains
> gated on landmark-model approval (no model bundled), and
> 10,000+ templates remain owner-later. Section 1 below is the
> historical 25 Dec 2026 audit of the legacy Android alpha; it
> does not describe the current Flutter app. Owner order:
> whole code per blueprint first, physical-device testing
> after.

---

## 1. Audit (historical, 25 Dec 2026) — hun tak ki hai, te galtiyan kithe ne

Repo `parmtech/TongCut` (public, MIT), audit 25 Dec 2026, Parmtech GitHub Remote rahi read-only.

### Exact state
- **main:** 26 files, Kotlin/Compose Android alpha 0.1.0, aakhri main commit 21 Oct 2026, 1 prerelease (debug APK, 20 Oct).
- Code sirf 4 Kotlin files, 547 lines total: `MainActivity.kt` 280, `VideoExporter.kt` 206, `EditorModel.kt` 42, 1 test file 19 lines (sirf 4 tests).
- **34 branches**, 26 open issues, **pull requests disabled** (`has_pull_requests: false`).
- Branch kamm main ton bahut agge hai: `development/capcut-parity-offline` main ton **396 commits ahead / 6 behind, 173 files (143 Kotlin)**; `development/capcut-parity` 373 ahead; `agent/A20-integration` 391 ahead. Matlab asal kamm branches te paya hai, main purana alpha hai.
- `agent/master`, `agent/worker-1`, `agent/worker-2` main ton 1 commit pichhe, 0 ahead — three-agent workflow kagaz te hai, amal vich nahi challeya.
- Release checklist de **11/11 item unchecked**. Device test kade nahi hoya. CI: main te source-check pass (21 Oct), emulator smoke fail hoya si.

### Galtiyan / gaps (numbered, blueprint ehna nu fix karda hai)
1. **Preview jhootha hai.** Preview original clip dikhaunda hai; filter, crop, multi-track composite live nahi dikhda. User jo vekhda hai, export oh nahi hunda. Eh editor di sab ton vaddi galti hai — preview te export ikko render graph ton aune chahide ne.
2. **Kamm khindya paya hai.** 34 branches, PRs disabled, koi merge path nahi. 396-commit branch bina review main vich nahi ja sakdi; hor der = hor conflict.
3. **Architecture ik file vich hai.** UI, state, import, timeline sab `MainActivity.kt` vich. Na project model, na undo/redo, na autosave, na layer/track system. Eh structure multi-track editor nahi ban sakda.
4. **Testing naam di hai.** 4 unit tests, 0 UI test, 0 export test, 0 device test. "Source implemented" nu "working" samajhna galti hai — README khud eh warning dinda hai, changi gall hai, par gate koi nahi.
5. **Export kamzor hai.** Media3 Transformer Android-only hai, device codec te nirbhar, foreground-only (app band = export band), 2160 short-side nu 4K kehna misleading si (README vich saaf kitta, changa), HDR/audio-layout fail cases handle nahi.
6. **Plan issues vich khindya hai.** 26 issues, har ik vadda (A01–A20 + P1–P6), koi sequence/dependency nahi, acceptance criteria kagazi. "CapCut 19.8.0 feature-parity" issue #1 ikko gate vich sab kujh mangda hai — eh kade pass nahi hunda, is layi kamm rukya.
7. **Licensing risk.** "CapCut parity", screenshot-level layout copy (issue #5), templates/effects — je assets ya exact UI copy hoya taan legal masla. Inspired-by theek hai, copy nahi. FFmpeg GPL builds vi licence faisla mangde ne (section 3).
8. **Release tayari zero.** Debug-signed APK prerelease vich hai, koi signing, koi store listing, koi privacy policy, minSdk 29 / targetSdk 35 purana pai gaya hai.
9. **Android-only soch.** SAF, MediaStore, Media3 — sab Android-specific. Cross-platform layi core dobara likhna pavega; purana code reference hai, foundation nahi.

### Jo changa hai, rakheya javega
- Offline-first, no broad storage permission, scoped storage — sahi soch.
- Honest README limitations, MIT licence, apna icon/branding.
- Branch work (143 Kotlin files) vich timeline/effects de experiments — salvage karke design sikhna hai, blind merge nahi.

---

## 2. Product definition

**TongCut = offline-first, premium, cross-platform video editor.** Ik project phone te shuru, desktop te khatam — ikko `.tongcut` project format, ikko feature set, har platform te native performance.

Principles:
1. **Preview = export.** Jo dikhda hai, ohi export hunda hai. Ikko render graph.
2. **Offline pehla.** Account bina, internet bina, watermark bina. Cloud/AI baad vich optional.
3. **Bug-free goal, testing naal-naal.** Har slice naal tests; feature "done" tadon jadon test + device evidence hove.
4. **Premium sab layi.** CapCut premium wale non-AI features saade kol free/premium — koi feature jaan-bujh ke kamzor nahi.
5. **Apni pehchan.** UX flow CapCut-style (home → editor → timeline → export) kyunki user nu oh aadat hai; par naam, rang, icon, assets, templates sab apne.

### AI scope (haje skip, hooks ready)
Skip: auto captions (speech-to-text), text-to-speech, AI background removal, auto reframe, AI video/image generation, AI avatars, transcript editing, smart search, voice cloning, AI music.
Hooks: `AiProvider` interface, caption track format (manual captions hun, auto baad vich), background-removal slot (chroma key hun, AI cutout baad vich), effect plugin API. AI aave taan UI dobara nahi banana pavega.
Note: beauty/retouch, stabilization, motion tracking, optical-flow slow-mo — eh "AI" nahi, classic CV/GPU features ne, eh **shamil ne**.

---

## 3. Stack decision

| Option | Fayda | Nuksan | Faisla |
|---|---|---|---|
| **Flutter + FFmpeg + GPU shaders** | Ikko UI code 5 platforms; desktop mature; timeline custom paint fast; team layi ik language (Dart) | FFmpegKit upstream retired — apna FFmpeg build/fork maintain karna pavega; preview GPU pipeline khud banana | **CHUNYA** |
| Compose Multiplatform (Kotlin) | Purana Kotlin code reuse; Android native feel | Desktop/iOS video pipeline kamzor, har platform da alag render code; iOS support nava | Nahi |
| React Native | Vadda ecosystem | Video timeline performance, desktop support kamzor | Nahi |
| Native har platform (5 apps) | Best performance | 5x kamm, 5x bugs, project format sync mushkil | Nahi |
| Tauri/Electron + WebCodecs | Web tech reuse | Mobile performance, codec support, store policy risk | Nahi |

**Chunya stack:**
- **UI/App:** Flutter (Dart), ikko codebase — Android, iOS, Windows, macOS, Linux.
- **Render/export engine:** FFmpeg (apna pinned build, LGPL configuration — GPL codecs avoid, taan ke app licence saaf rahe; je GPL feature chahida hoya taan alag faisla). Har platform layi CI vich native build, version pin, checksum.
- **Preview:** GPU shader pipeline (Flutter texture + platform GPU: Metal/Vulkan/OpenGL rahi shader graph) — ohi effect graph jo export FFmpeg filtergraph vich translate hunda hai. Preview/export parity test naal sabit.
- **Core logic:** Pure Dart `tongcut_core` package — project model, timeline, undo/redo, keyframes, serialization. Zero platform dependency, 100% unit-testable.
- **Platform layer:** Sirf file picker, gallery/save, share, notifications, hardware encoder probe — chhote adapters har OS layi.
- **Beauty/CV:** On-device face landmark model (permissive licence wala, e.g. MediaPipe-style) + GPU shaders. Koi cloud nahi, koi photo upload nahi.

Licence saaf rakho: FFmpeg LGPL build, third-party notices app vich, har asset (font/music/sticker/template) da licence record repo vich. CapCut da kuch vi nahi.

---

## 4. Architecture

```
tongcut/
  packages/
    tongcut_core/     # project model, timeline, tracks, clips, keyframes,
                      # undo/redo, effects graph, .tongcut format, migrations
    tongcut_render/   # effect graph -> GPU shaders (preview) +
                      # effect graph -> FFmpeg filtergraph (export), parity tests
    tongcut_media/    # probe, thumbnails, waveform, proxy generation, cache
  apps/
    tongcut/          # Flutter app (5 platforms), UI, screens, timeline widget
  native/
    ffmpeg/           # pinned FFmpeg build scripts per platform + licences
  assets/             # apne fonts, stickers, templates, LUTs (licence record naal)
  docs/               # blueprint, feature matrix, release checklist, decisions
```

- **Project format `.tongcut`:** JSON manifest + media references (copy ya link, user choice), versioned schema, migration har version layi, autosave har change te, crash recovery.
- **Timeline model:** Tracks (video, overlay, text, sticker, audio, caption, effect), clips, transitions, keyframes har property te, speed curves, masks, chroma, adjustment layers.
- **Undo/redo:** Command pattern, poori history, har edit reversible.
- **Proxy editing:** 4K/8K source layi auto proxy, export original ton. Low-end phone te vi smooth.
- **Export queue:** Background export, progress, cancel, pause/resume jithe OS allow kare; export fail = saaf error + retry, adhoori file gallery vich nahi.

---

## 5. Feature list — CapCut premium (non-AI), sab shamil

Har feature premium-level, koi "lite" version nahi. AI wale section 2 mutabik skip.

### Editing core
Multi-track timeline (video/overlay/text/sticker/audio/caption/effect tracks), split, trim, ripple delete, reorder, duplicate, replace clip, freeze frame, reverse, speed 0.1x–100x + speed curves, optical-flow smooth slow motion, transitions (apni library), keyframes har property te (position/scale/rotate/opacity/volume/effects) + keyframe graphs, canvas ratios (9:16, 16:9, 1:1, 4:5, original, custom), crop/rotate/flip, zoom/pan, markers, magnet snapping, undo/redo, autosave, project drafts.

### Colour & effects
Filters (apni library), adjustment (brightness, contrast, saturation, exposure, highlights, shadows, temperature, tint, sharpness, vignette, grain, fade), HSL, curves, colour wheels, LUT import (.cube) + apne LUTs, video effects, body effects, photo effects, transitions pack, animation in/out/combo har layer layi.

### Beauty & retouch (premium, shamil)
Face retouch: smooth skin, whiten teeth, brighten eyes, remove blemishes/dark circles, face reshape (slim face, jaw, cheek, forehead, chin, nose, lips, eyes size), body reshape (slim body, waist, legs, head size), makeup (lipstick, blush, eyeshadow, eyebrows, eyelashes, contact lenses — apne assets), hair colour/style effects, portrait lighting. Sab on-device, real-time preview, strength sliders, before/after compare.

### Overlay & compositing
Overlay video/photo, PiP, blend modes, opacity, masks (linear, circle, rectangle, custom shape, feather), chroma key (green/blue screen, spill suppression), cutout manual brush, motion tracking (point/object track, layer attach), stabilization, background blur/colour/image, frame/border.

### Text & captions
Text layers, apne fonts (Punjabi/Gurmukhi font lazmi), text styles, stroke/shadow/glow/background, text animation, stickers (apni library), manual captions/subtitles, SRT import/export, caption styles, lyrics-style text. (Auto captions = AI, baad vich hook ready.)

### Audio
Multi-track audio, music library (apni/licensed), sound effects, voiceover recording, volume keyframes, fade in/out, ducking, noise reduction (classic DSP), voice effects (pitch, echo, robot, chipmunk etc.), equalizer, loudness normalization, beat markers, audio extract, waveform display, mute/solo per track.

### Export
720p/1080p/2K/4K (device support mutabik, sach dass ke), 24/25/30/50/60 fps, H.264/H.265 (jithe hardware hove), bitrate control, MP4/MOV, GIF, audio-only export (MP3/WAV), cover/thumbnail export, watermark-free, batch export, export presets per platform (TikTok/Reels/Shorts/YouTube sizes — naam sirf size layi, branding nahi).

### Templates & assets
Apne templates (user apna project template bana ke save kare, dooje nu bhej sake), sticker/font/music/LUT packs offline bundle, asset licence record har item da.

### Photo mode
Photo editor: crop, filters, beauty, text, stickers, collage, background blur — video editor de naal ikko app.

---

## 6. Device plan — kehda feature, kehde device te

Usool: **feature sab platforms te ikko; farak sirf performance te screen size da.** Koi feature jaan-bujh ke kise platform ton rokeya nahi javega. Jithe hardware kamzor hai, othe proxy/quality auto-ghat, par feature maujood.

| Device class | Examples | UI | Performance rule |
|---|---|---|---|
| Android low-end | 3–4 GB RAM phone | Phone layout, bottom toolbar | Proxy editing default, preview 720p, export 1080p tak salah; beauty/stabilization chale par slow warning |
| Android mid/flagship | Pixel, Samsung S/A series | Phone layout | Full features, 4K export jithe encoder hove |
| Android tablet / foldable | Galaxy Tab, Pixel Fold | Tablet layout, side panels | Full features, keyboard shortcuts |
| iPhone | iPhone 12+ (purane te proxy) | Phone layout, iOS share sheet | Full features; 4K/H.265 hardware mutabik |
| iPad | iPad Air/Pro | Tablet layout, Pencil support timeline layi | Full features |
| Windows desktop | Windows 10/11, x64 + ARM | Desktop layout: media bin, preview, inspector, timeline, shortcuts, drag-drop | Full features, batch export, GPU encode probe |
| Mac | Apple Silicon + Intel | Desktop layout, macOS native menus | Full features, VideoToolbox encode |
| Linux desktop | Ubuntu/Debian/Fedora, x64 + ARM | Desktop layout | Full features; encoder availability sach dass ke (VAAPI jithe hove) |

Har platform layi:
- **Screen sizes:** phone portrait editor (CapCut-style), tablet landscape, desktop widescreen — ikko design system, responsive.
- **Input:** touch gestures phone te; mouse, keyboard shortcuts, drag-drop desktop te; stylus tablet te.
- **Files:** phone gallery/Files, desktop folder drag-drop; project ik platform ton dooje te `.tongcut` file naal khule.
- **Store:** Google Play, Apple App Store, Microsoft Store/direct, Mac App Store/direct (notarized), Linux AppImage/Flatpak.

---

## 7. Phases — MVP pehla, fer premium poora

Har phase da gate: tests pass + device evidence + feature matrix update. Gate bina agli phase nahi.

**Phase 0 — Foundation (repo saaf karo).** PRs enable, branch consolidation (section 8), Flutter monorepo scaffold 5 platforms, CI har platform layi, FFmpeg pinned build, core model + tests, design system. Gate: khali app 5 platforms te build + CI green.

**Phase 1 — MVP editor.** Import, multi-track timeline basic, split/trim/reorder, text, stickers basic, music/audio track, filters, canvas, export 1080p, autosave, undo/redo, preview=export parity. Gate: phone + desktop te asal video edit karke export, test suite green.

**Phase 2 — Pro editing.** Keyframes + graphs, speed curves, optical flow, transitions library, masks, chroma key, motion tracking, stabilization, colour tools (HSL/curves/wheels/LUT), adjustment layers, proxy editing, 4K/H.265 export. Gate: har feature da test + preview/export parity test.

**Phase 3 — Beauty & premium.** Face/body retouch poora, makeup, hair, portrait, effects packs, templates, photo mode, caption styles + SRT, audio studio (ducking, EQ, voice effects, noise reduction). Gate: beauty real-time preview mid phone te, on-device sabit (koi network call nahi).

**Phase 4 — Polish & release.** Performance profiling, accessibility (screen reader, large text, Punjabi/English/Hindi UI), store listings, signing, privacy policy, beta testing, crash reporting (opt-in). Gate: release checklist 100%, har platform signed build.

**Phase 5 — AI (baad vich, hun nahi).** Auto captions, TTS, AI cutout, auto reframe — hooks pehle ton ready, provider faisla tadon.

---

## 8. Branch consolidation plan

34 branches nu blind merge nahi karna. Order:
1. **PRs enable karo** repo settings vich. Bina PR koi merge nahi.
2. **Salvage audit:** `development/capcut-parity-offline` (396 ahead, 143 Kotlin files) te baki vaddi branches ton sirf design/feature seekhna — ki banaya si, ki challeya, ki fail hoya. Report `docs/SALVAGE.md` vich.
3. **Archive tag:** har purani branch da tag `archive/<branch>-20261225` la ke, fer branch delete sirf Ramanpreet di approval naal. Kamm gum nahi hoga, repo saaf ho javega.
4. **Nava structure:** `main` stable, har slice di apni branch `slice/<naam>`, PR + CI green + review bina merge nahi. Ik worker ik slice, shared files te overlap nahi.
5. **26 purane issues:** band karke nave phase-wise issues banao (section 10 slices). Purane A01–A20/P1–P6 plan retire — oh Android-only si.

Purana Kotlin alpha `legacy/android-alpha` tag te rakho reference layi; nava Flutter app main vich.

---

## 9. Testing & release gates

- **Unit tests:** `tongcut_core` har model/command/keyframe/format migration; coverage gate core te 90%+.
- **Parity tests:** ikko project, preview frame vs export frame — pixel-diff threshold vich. Eh gate har effect layi.
- **Golden tests:** timeline UI, editor screens phone/tablet/desktop sizes te.
- **Integration tests:** import → edit → export asal sample videos naal, har platform CI vich (Android emulator, iOS simulator, Windows/macOS/Linux runners).
- **Device matrix:** low-end Android, Pixel, Samsung, iPhone, iPad, Windows laptop, Mac, Linux — har release ton pehla asal device te smoke test, result record.
- **Performance gates:** preview fps, export time, memory — number naal, andaze naal nahi. Regression = merge block.
- **Release checklist:** signed builds (keystore/certificate repo vich kade nahi), store policy, privacy, licence notices, versioned changelog.
- **iOS sach:** iPhone build layi Mac + Apple Developer account ($99/year) lazmi hai. Eh bina iOS release nahi ho sakdi — pehle din ton plan vich rakho, aakhir te surprise nahi.
- **Bug-free usool:** bug mile taan pehla failing test, fer fix, fer regression test permanent. Feature bina test merge nahi.

---

## 10. Worker slices — S0-S18 (historical plan; all merged, see docs/STATUS.md)

Har slice: ik branch, ik PR, tests naal, gate pass bina merge nahi. Workers parallel chal sakde ne jithe file overlap nahi.

| Slice | Kamm | Gate |
|---|---|---|
| S0 | Repo saaf: PRs enable, archive tags, purane issues band, nave issues | Repo settings sabit, koi branch gum nahi |
| S1 | Flutter monorepo scaffold, 5 platform builds, CI | 5 builds CI green |
| S2 | `tongcut_core`: project/timeline/track/clip model + `.tongcut` format + undo/redo | Unit tests 90%+ core |
| S3 | FFmpeg pinned LGPL build har platform, licence notices | Har platform probe/export smoke |
| S4 | Design system + home/editor shell (phone/tablet/desktop responsive) | Golden tests 3 sizes |
| S5 | Import + media bin + thumbnails/waveform + proxy | Asal files naal integration test |
| S6 | Timeline widget: tracks, split/trim/reorder, snapping, zoom | Widget + gesture tests |
| S7 | Preview GPU pipeline + effect graph (filters, crop, transform) | Preview/export parity test |
| S8 | Export pipeline: presets, progress, cancel, background | Export asal video, har platform |
| S9 | Text/stickers/captions manual + SRT + Punjabi font | Render parity + SRT round-trip |
| S10 | Audio: tracks, music, voiceover, ducking, EQ, fades | Audio sync test |
| S11 | Keyframes + speed curves + transitions | Keyframe interpolation tests |
| S12 | Colour: HSL/curves/wheels/LUT/adjustment layers | Parity tests har tool |
| S13 | Masks + chroma key + blend modes + PiP | Parity tests |
| S14 | Stabilization + motion tracking + optical flow | Sample video evidence, number naal |
| S15 | Beauty: face landmarks + retouch/reshape/makeup shaders | On-device sabit, real-time mid phone |
| S16 | Templates + asset packs + photo mode | Licence record har asset |
| S17 | Accessibility + Punjabi/English/Hindi UI + performance pass | Screen reader traversal, perf numbers |
| S18 | Signing, stores, beta, release checklist poora | Signed builds har platform |

Phase mapping: S0–S4 = Phase 0, S5–S10 = Phase 1 MVP, S11–S14 = Phase 2, S15–S16 = Phase 3, S17–S18 = Phase 4.

---

## 11. Risks — saaf gallan

1. **Eh vadda project hai.** CapCut de pichhe vaddi team hai. Saada rasta phase-wise hai: MVP pehla asal use layi, premium fer. Ikko vaari sab da vaada koi nahi karega.
2. **FFmpeg maintenance.** Upstream FFmpegKit retired hai; apna build pin + security update zimmedari saadi hai. LGPL configuration rakho taan licence saaf.
3. **Beauty quality.** Face reshape/retouch CapCut level te liana mushkil hai; on-device model + shader tuning vich samay lagega. Pehla version changa, fer behtar — jhootha daava nahi.
4. **iOS gate.** Mac + Apple Developer account bina iOS build/release nahi. Faisla pehle hafte vich.
5. **Store policies.** Music/sticker/template licence saaf na hoya taan store reject. Har asset da record lazmi.
6. **Performance low-end te.** Proxy + quality scaling bina low-end phone te app rukegi. Phase 1 ton hi proxy.
7. **Branch salvage samay.** 396-commit branch ton seekhna hai, copy nahi; oh Android-only code hai.

## 12. Agle kadam (exact)

1. Eh blueprint approve → repo vich `docs/BLUEPRINT.md` ban ke jave (PR rahi).
2. S0 shuru: PRs enable, archive tags, issues reset.
3. S1–S4 parallel workers, har slice PR + CI + tests.
4. Har phase gate te Ramanpreet nu exact report: ki baneya, ki test hoya, ki baki hai.
5. Kamm rukega nahi jadon tak project poora nahi — par har daava evidence naal.
