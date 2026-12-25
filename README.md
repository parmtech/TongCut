# TongCut

Offline-first, premium, cross-platform video editor — one Flutter
codebase for Android, iPhone/iPad, Windows, macOS and Linux, one
`.tongcut` project format. Own code, own assets, own branding;
CapCut-inspired UX flow only, no CapCut code or assets. AI features
are skipped for now (hooks ready); everything else premium-level,
including on-device beauty/retouch.

**Status: integration phase, not a release.** The editor flow
(import → edit → preview → export) is wired and proven on
Linux/desktop with system FFmpeg and synthetic media; no real-device
run has happened yet on any platform. Exact proven vs NOT RUN:
[`docs/STATUS.md`](docs/STATUS.md) and
[`docs/DEVICE_MATRIX.md`](docs/DEVICE_MATRIX.md). Do not read this
README as a readiness claim.

## Layout

| Path | What |
|---|---|
| `apps/tongcut/` | Flutter app (5 platforms), timeline, GPU shader preview |
| `packages/tongcut_core` | Project model, timeline, undo/redo, keyframes, format |
| `packages/tongcut_media` | Probe, thumbnails, waveform, proxy, cache |
| `packages/tongcut_render` | Effect graph → GPU preview + FFmpeg export graph |
| `packages/tongcut_export` | Presets, capability/encoder matrix, job queue |
| `packages/tongcut_colour` / `_motion` / `_track` / `_text` | Colour, animation, tracking/stabilize, text/captions |
| `packages/tongcut_beauty` | On-device beauty pipeline (synthetic-fixture proven) |
| `packages/tongcut_l10n` | EN / Punjabi (Gurmukhi) / Hindi UI strings |
| `native/ffmpeg/` | Pinned LGPL-clean FFmpeg build scripts + licence gates |
| `tools/device_smoke/` | Synthetic media + device smoke checklist harness |
| `docs/` | Blueprint, status, device matrix, accessibility, release |

## Verify locally

```sh
# Pure-Dart packages (example: core)
cd packages/tongcut_core && dart analyze && dart test/run_tests.dart

# App (needs Flutter; real-FFmpeg integration test needs ffmpeg/ffprobe)
cd apps/tongcut && flutter pub get && flutter analyze && flutter test

# Device smoke harness self-test + synthetic media (needs ffmpeg/ffprobe)
python3 tools/device_smoke/test_smoke_checklist.py
tools/device_smoke/make_synthetic_media.sh /tmp/tongcut-smoke-media
```

## Device testing

No device matrix cell is proven yet. To run the first honest pass
on a Mac, Android phone or iPhone, follow
[`docs/DEVICE_SMOKE.md`](docs/DEVICE_SMOKE.md) — it generates
synthetic media, walks the per-platform runbook, and records
pass/fail/NOT RUN per checklist line so
[`docs/DEVICE_MATRIX.md`](docs/DEVICE_MATRIX.md) can be filled
from evidence, not memory. Screen-reader pass:
[`docs/SCREEN_READER_TRAVERSAL.md`](docs/SCREEN_READER_TRAVERSAL.md).

## Rules

See [`AGENTS.md`](AGENTS.md): branch + PR + green CI only, never
direct to `main`, no branch deletion without owner approval, AI
hooks only, exact tallies, NOT RUN means not run. Licence: MIT
(see `LICENSE`); FFmpeg builds are LGPL-configured — see
`native/ffmpeg/LICENCE_NOTICES.md` and `docs/LICENCES.md`.
