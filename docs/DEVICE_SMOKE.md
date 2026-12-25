# TongCut — device smoke runbook (owner Mac / Android / iPhone)

Purpose: fill `docs/DEVICE_MATRIX.md` honestly. Today every
real-device cell is **NOT RUN**. One run of this runbook = one
device, one build, one JSON record where every checklist line is
pass / fail / blocked **with evidence**. A line you did not do
stays NOT RUN and the record does not validate — that is the point.

Harness: `tools/device_smoke/` (synthetic media + checklist CLI,
stdlib Python 3 + FFmpeg; no account, no network, no personal media).

## 0. Before any device

```sh
# On a machine with python3 + ffmpeg (Mac/Linux; Windows: Git Bash/WSL)
tools/device_smoke/make_synthetic_media.sh ~/tongcut-smoke-media
python3 tools/device_smoke/smoke_checklist.py list   # the 10 lines
```

Copy `~/tongcut-smoke-media/` to the device (AirDrop / USB / Files).
Record the exact build + commit you will install; a run against an
unknown build proves nothing.

Start the record (example values — use your real ones):

```sh
python3 tools/device_smoke/smoke_checklist.py init \
  --platform macos --device "MacBook Air M2" --os "macOS 15.x" \
  --build "0.2.0+1" --commit be186918 --tester "Ramanpreet" \
  --out ~/tongcut-smoke-macos.json
# after each step:
python3 tools/device_smoke/smoke_checklist.py set \
  ~/tongcut-smoke-macos.json install_launch pass \
  --evidence "launched in aeroplane mode, home shown, shot IMG_001"
python3 tools/device_smoke/smoke_checklist.py validate ~/tongcut-smoke-macos.json
python3 tools/device_smoke/smoke_checklist.py summary  ~/tongcut-smoke-macos.json
```

`pass`/`fail`/`blocked` without `--evidence` is refused. `validate`
exits 1 while anything is NOT RUN. Only a validated record may flip
DEVICE_MATRIX cells; paste its `summary` row + link the record.

## The 10 lines (same on every platform)

1. **install_launch** — install recorded build, go offline
   (aeroplane mode / Wi-Fi off), launch, create project.
2. **synthetic_media_import** — import the synthetic landscape +
   portrait clips, photo and tone; durations correct on timeline.
3. **edit_timeline** — split at playhead, trim, reorder, undo, redo.
4. **preview_filter_text** — filter preset + text layer, play;
   note jank/thermal; fps only if measured, never guessed.
5. **beauty_slider** — one beauty slider + before/after; if the
   build has no landmark model, record that honest state as
   `blocked` with the reason — not a pass.
6. **export_1080p** — export 1080p, play in the platform player,
   check audio sync + duration. Note encoder actually used.
7. **autosave_recovery** — kill mid-edit, relaunch, compare state.
8. **screen_reader** — full traversal, docs/SCREEN_READER_TRAVERSAL.md.
9. **large_text** — largest system text / 200% zoom, home + editor.
10. **record_complete** — file issues for every fail/blocked line,
    then validate + summary into DEVICE_MATRIX via PR.

## Per-platform notes

### Mac (owner machine — do this first)
- Build/run: `cd apps/tongcut && flutter run -d macos` (dev) or the
  release build from CI/`flutter build macos --release`. Unsigned
  local builds may need right-click → Open once; record that.
- Desktop FFmpeg: export path uses system/bundled FFmpeg — record
  `ffmpeg -version` first line in the export evidence.
- Screen reader: VoiceOver (Cmd+F5). Large text: System Settings →
  Accessibility → Display → Larger Text, plus app zoom if present.
- Kill test: Cmd+Q is graceful — use Force Quit (Cmd+Opt+Esc).

### Android phone
- Install: `flutter build apk --debug` (or release once signing is
  owner-approved) then `adb install -r <apk>`, or `flutter run`.
  Record `adb shell getprop ro.product.model` + Android version.
- **Known honest limit:** bundled native FFmpeg is not in the app
  yet, so import/export may fail with the gateway's stated reason.
  Record that verbatim as fail/blocked — it is the expected result
  until the native build lands, not a tester mistake.
- Screen reader: TalkBack (Settings → Accessibility). Large text:
  Settings → Display → Font size = Largest. Kill: swipe from Recents.

### iPhone / iPad
- Needs the owner's Mac + Apple developer account: open
  `apps/tongcut/ios/Runner.xcworkspace`, set your team, run on the
  device (`flutter run -d <device-id>`). Record iOS version + model.
  CI's `--no-codesign` build is **not** installable — do not record
  it as a device run.
- Same bundled-FFmpeg limit as Android: record the honest failure.
- Screen reader: VoiceOver (Settings → Accessibility, or triple-click
  side button). Large text: Accessibility → Display & Text Size →
  Larger Text = max. Kill: swipe up from app switcher.

### Windows / Linux (when available)
- Windows: CI release build or `flutter build windows --release`;
  Narrator (Win+Ctrl+Enter) + NVDA if installed; 200% display scale.
- Linux: `flutter build linux --release`; Orca; system FFmpeg
  version recorded as on Mac.

## After the run

1. `validate` must pass (complete ≠ all-pass; evidenced fails count).
2. PR updating `docs/DEVICE_MATRIX.md`: summary row, flip only the
   cells this record proves, link issues for fails. Never delete a
   NOT RUN without the superseding run.
3. Update `docs/STATUS.md` proven/NOT RUN lists in the same PR.
