# TongCut — agent rules (Flutter cross-platform)

TongCut is an offline-first, premium, cross-platform video editor:
one Flutter/Dart codebase for Android, iOS/iPad, Windows, macOS and
Linux, one `.tongcut` project format, own code and own assets.
UX flow is CapCut-inspired; **no CapCut code, assets, templates,
fonts, music, effects or trademarks**. Blueprint: `docs/BLUEPRINT.md`.
Current truth: `docs/STATUS.md` (proven vs NOT RUN) — read it first.

The legacy Kotlin/Compose Android alpha (`app/`, Media3) and the old
three-agent workflow (Master / Worker 1 / Worker 2, `agent/master`,
`agent/worker-1/2`, `.codex/` agent caps) are **retired**. Do not
assign work to them, do not extend the Kotlin app, and do not treat
`docs/THREE_AGENT_WORKFLOW.md` as current process. Legacy code stays
only as reference until the owner approves its removal.

## Architecture (do not re-litigate per slice)

- `apps/tongcut/` — Flutter app (5 platforms), UI, timeline widget,
  GPU shader preview (`shaders/tongcut_preview.frag`).
- `packages/tongcut_*` — pure-Dart packages: `core` (project model,
  timeline, undo/redo, keyframes, format), `media`, `render`
  (effect graph → GPU shader preview + FFmpeg filtergraph export),
  `export`, `colour`, `motion`, `track`, `text`, `beauty`, `l10n`.
  Zero platform dependency in packages; platform code is thin
  adapters in the app (file picker, gallery/save, share, encoder probe).
- `native/ffmpeg/` — pinned, LGPL-clean FFmpeg builds per platform.
  GPL/nonfree encoders (libx264/libx265 etc.) are refused by the
  export args builder; software fallbacks are OpenH264 / Kvazaar /
  libvpx-vp9 / SVT-AV1 plus hardware encoders where proven.
- **Preview = export.** One render graph drives both. Never ship a
  preview that shows the unfiltered clip as if it were the result;
  unsupported preview paths fall back honestly with the reason stated.
- **AI is skipped for now — hooks only.** `AiProvider` interface,
  manual caption track, chroma-key slot, effect plugin API. Do not
  add auto captions, TTS, AI cutout/reframe/generation/avatars,
  voice cloning or AI music without an explicit owner decision.
  Beauty/retouch, stabilization, tracking and optical-flow slow-mo
  are classic CV/GPU features and are in scope, on-device only.
- Offline-first: no account, no network, no watermark required to
  edit or export. No photo/video upload for beauty or anything else.

## Workflow

- GitHub work goes through the **Parmtech GitHub Remote only**
  (never the built-in GitHub connector or the browser for GitHub).
- **Never push direct to `main`.** Every change: its own branch
  (`feat/<slice>-<name>`), a pull request, merge only when CI is
  green on the exact PR head. No force-push to shared branches,
  never overwrite another worker's branch.
- **No branch deletion** without explicit owner approval. Old
  branches are archive-tagged first (`archive/<branch>-<date>`).
- One worker, one slice, disjoint file ownership where possible.
  Shared files (STATUS, DEVICE_MATRIX, workflows) are hand-merged
  against current `main`, never wholesale-copied from a stale tree.
- Slice/device issues stay open until their device/CI gate is
  proven, even when model + unit tests have merged.

## Verification and honesty

- Report **exact tallies** (pass/fail/skip, assertions where the
  harness counts them) and the exclusion list of every run. A
  scoped, chunked, synthetic or local run is never a "full pass",
  a device pass, or release readiness.
- A feature is "done" only with tests **and**, where it touches a
  device, recorded device evidence (`docs/DEVICE_MATRIX.md`,
  `docs/DEVICE_SMOKE.md`). CI runner builds are build evidence,
  not device evidence. Unrun cells say **NOT RUN** — never delete
  a NOT RUN without replacing it with the run that superseded it.
- Saving a setting, recording a preview, or generating a shader
  string is not proof of serving, delivery, login, GPU execution
  or export. Claim only what was executed and measured; state
  numbers (parity diffs, fps, export time) only when measured.
- Run before opening a PR, as applicable to the slice:
  `dart analyze` + `dart test/run_tests.dart` in each touched
  package; `flutter analyze` + `flutter test` in `apps/tongcut`;
  the slice's smoke/parity tool. Record the exact results in the PR.
- Fail closed: export to temp then promote on success, signing
  gates fail without credentials, import validation rejects
  honestly, unsupported paths say why instead of silently dropping
  tracks/effects.

## Safety and licensing

- Never commit secrets, keystores, certificates, provisioning
  profiles or signing passwords. Signing config reads git-ignored
  files / CI secret **names** only. Store submission, notarization
  and signed production builds happen only on owner go-ahead.
- Every bundled asset (font, sticker, music, LUT, template, model)
  needs a licence record in the repo before it lands. Prefer
  permissive licences; FFmpeg stays LGPL-configured.
- Preserve application/bundle IDs and the `.tongcut` format's
  versioned migrations; never edit a shipped migration.
- Accessibility and l10n are gates, not polish: labels from
  `tongcut_l10n` (EN/PA/HI), Matte Lemon `#E8E277` on carbon only
  (never on white), screen-reader traversal per
  `docs/SCREEN_READER_TRAVERSAL.md` + `docs/ACCESSIBILITY.md`.
