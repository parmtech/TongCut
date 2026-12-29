# TongCut — Device Matrix (honest evidence record)

Updated: 2026-12-27 (main `19c13d52`: since the ~62% recount at `dabae11a` (#116), canvas depth #118, template backlog #119, template-button wrap fix #120, timeline completeness #121, shader-preview parity #122 and audio depth 2 #123 merged on host/CI evidence only — canvas/timeline/preview-parity/audio device behaviour, GPU shader execution, waveform/loudness/extract and screen-reader traversal all NOT RUN; still no real-device run — every cell below remains NOT RUN, device/store layer unchanged at ~10%). Rule: a cell says **NOT RUN** unless a real run
happened and is recorded with date + build + result. CI runner builds are
build evidence, not device evidence. Nothing below claims a real-device
test that did not happen.

## Evidence that exists today

| Evidence | Where | Result |
|---|---|---|
| Flutter analyze + widget tests | GitHub CI `flutter-ci` (ubuntu) | Pass (S1/S4 PRs) |
| Linux release build | GitHub CI `flutter-ci` (ubuntu) | Pass |
| Android debug APK build | GitHub CI `flutter-ci` (ubuntu) | Pass (debug-signed; not a release) |
| Windows release build | GitHub CI `flutter-ci` (windows) | Pass (unsigned) |
| macOS release build + iOS release build (`--no-codesign`) | GitHub CI `flutter-ci` (macos), PR #77 head 2c3156b4 | Pass (build evidence only; unsigned, no device/simulator run; earlier S1 attempts were queue-cancelled) |
| Pure-Dart package tests (core/media/render/export/text/motion/colour/track/beauty/l10n) | Local Linux host + CI for core | Pass, exact tallies in docs/STATUS.md |
| Beauty pipeline on synthetic face/image | Local Linux host, `packages/tongcut_beauty/test/run_pipeline_tests.dart` | Pass (128 checks, I4); synthetic fixture only |
| Beauty GPU shader compile/run | — | **NOT RUN** (no GPU/device run; shader text is contract-tested only) |
| Real face landmark detection | — | **NOT RUN** (MediaPipe Face Landmarker chosen/recommended in docs/BEAUTY_MODEL_LICENCES.md and the fail-closed adapter merged in L3, but no model bundled and owner bundling approval pending; synthetic provider only) |
| Android bundled FFmpeg packaging | GitHub CI `android-ffmpeg` arm64-apk job | arm64-v8a LGPL .so set staged into jniLibs, release APK contents verified (build evidence only) |
| Android emulator import/export plumbing | GitHub CI `android-ffmpeg` emulator-x86_64 job (API 34) | Emulator only: app launch, bundled ffmpeg/ffprobe execution, synthetic MediaCodec export, MediaStore publish/copy-back. NOT a real device; picker UI not automated |
| iOS bundled FFmpeg packaging | GitHub CI `ios-ffmpeg` device build | device-arm64 LGPL frameworks/XCFrameworks staged + embedded, unsigned release app contents verified (build evidence only) |
| iOS simulator import/export plumbing | GitHub CI `ios-ffmpeg` XCTest on iPhone simulator | Simulator only: in-process VideoToolbox generate, ffprobe, frame extract, export transcode + progress, Photos save. NOT a real iPhone; PHPicker UI not automated |
| Device smoke harness mechanics (synthetic media + checklist record/validate/summary) | Local Linux host + CI `device-smoke-ci` (ubuntu runner) | Pass (J4 self-tests + media generation); harness evidence only, **not** a device run |

| Preview-audio native players (Android MediaPlayer, iOS/macOS AVAudioPlayer) | GitHub CI compile + local host mix tests (M1, PR #92) | Compile/host evidence only; device playback **NOT RUN** |
| Mobile drafts directory + photo export | Local flutter 135 pass / 0 fail / 15 skip + CI 12/12 on exact head `46ac4a8d` (M2, PR #94, main `55974f38`) | Host/CI evidence only; real-device drafts/photo publish **NOT RUN** |
| Design screenshots from code | Local headless capture harness (M3, PR #93) | 15 headless renders of real screens; not device screenshots, no device behaviour proven |
| Android decoder-texture preview (MediaPlayer → SurfaceProducer, identity graphs only) | Host selection/fallback tests + CI compile (decoder-texture slice) | Compile/host evidence only; real-device playback/seek/rotation **NOT RUN** — docs/DECODER_TEXTURE_PREVIEW.md |
| iOS/macOS decoder-texture preview (AVPlayerItemVideoOutput → CVPixelBuffer, identity graphs only) | Host selection/fallback tests + CI compile (slice 10) | Compile/host evidence only; real-device playback/seek/rotation-metadata fallback **NOT RUN** — docs/DECODER_TEXTURE_PREVIEW.md |
| Canvas depth / timeline completeness / shader-preview parity / audio depth 2 (#118/#121/#122/#123) | Local host + CI evidence as recorded in docs/STATUS.md rows (host pixel/export/parity/loudnorm proofs, headless screenshots from code) | Host/CI evidence only; real-device canvas/timeline/GPU-preview/waveform/loudness/extract/WebVTT behaviour and preview fps **NOT RUN** — docs/CANVAS.md, docs/TIMELINE_COMPLETENESS.md, docs/PREVIEW_PARITY.md, docs/AUDIO_DEPTH2.md |

## Real-device matrix — all NOT RUN until recorded

| Device class | Example target | Install/launch | Import→edit→export smoke | Beauty real-time | Result |
|---|---|---|---|---|---|
| Android low-end (3–4 GB RAM) | TBD owner/beta device | NOT RUN | NOT RUN | NOT RUN | — |
| Android mid/flagship | Pixel / Samsung A/S | NOT RUN | NOT RUN | NOT RUN | — |
| Android tablet / foldable | Galaxy Tab / Pixel Fold | NOT RUN | NOT RUN | NOT RUN | — |
| iPhone (12+) | Owner/beta iPhone | NOT RUN | NOT RUN | NOT RUN | — |
| iPad | iPad Air/Pro | NOT RUN | NOT RUN | NOT RUN | — |
| Windows laptop | Windows 10/11 x64 | NOT RUN (CI build only) | NOT RUN | NOT RUN | — |
| Mac (Apple Silicon) | Owner's Mac | NOT RUN (CI build only) | NOT RUN | NOT RUN | — |
| Mac (Intel) | TBD | NOT RUN | NOT RUN | NOT RUN | — |
| Linux desktop | Ubuntu/Debian x64 | NOT RUN (CI build only) | NOT RUN | NOT RUN | — |

## Smoke checklist per device (record every line)

Executable runbook: `docs/DEVICE_SMOKE.md` (owner Mac / Android /
iPhone steps) with `tools/device_smoke/` — synthetic media
generator + checklist CLI that refuses unevidenced pass/fail and
will not validate a record with NOT RUN lines. Screen-reader line:
`docs/SCREEN_READER_TRAVERSAL.md`.

1. Install signed build (record version+build, commit, signing identity name).
2. Launch offline (aeroplane mode): home screen, create project.
3. Import own sample video/photo/audio; timeline trim/split/reorder.
4. Preview with filter + text + beauty slider; note preview fps feel and
   any jank/thermal warning (numbers if measurable, else say so).
5. Export 1080p; play exported file in the platform player; check audio sync.
6. Kill + relaunch: autosave/project recovery intact.
7. Screen reader pass (TalkBack/VoiceOver/Narrator/Orca): home + editor
   reachable controls announced. NOT RUN anywhere yet.
8. Record: device model, OS version, build, date, tester, pass/fail per
   line, issues filed. A row moves off NOT RUN only with this record.

## Performance gates (to measure, not yet measured)

- Beauty preview fps on a mid Android phone and an iPhone: **NOT RUN**.
- 1080p/4K export time + peak memory per device class: **NOT RUN**.
- Low-end proxy-editing smoothness: **NOT RUN**.

## How to update this file

Add a dated row under "Evidence that exists" and flip the matrix cell,
linking the PR/issue with the raw validated smoke record
(`smoke_checklist.py summary` row). Never delete a NOT RUN without
replacing it with the run that superseded it.
