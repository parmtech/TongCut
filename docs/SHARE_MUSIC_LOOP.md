# Native share sheet + music auto-loop / beat-grid trim

Base: main `b6ed9128` (music/templates PR #114, wrap fix #115).
AI untouched. Own assets only; no new third-party music/assets
(AndroidX Core 1.13.1, Apache-2.0, pinned in
`apps/tongcut/android/app/build.gradle.kts` for FileProvider).

## Share sheet (`lib/share/share_sheet.dart`)

One Dart contract — `shareFile(path, subject, text)` over method
channel `au.parmtech.tongcut/share` — with honest per-platform
behaviour. A missing/empty file is refused before any platform
call, so a partial export can never be shared as finished. The
native calls return once the sheet is *presented*; whether the
user then sent the file anywhere is not claimed.

| Platform | Behaviour |
|---|---|
| Android | `ACTION_SEND` chooser, file as a `FileProvider` content URI (`res/xml/file_paths.xml`: app-private files/cache + app-specific external only, temporary read grant to the chosen app, no storage permission), real MIME type |
| iOS/iPad | `UIActivityViewController` with the file URL (+ text, subject), popover-anchored on iPad |
| macOS | `NSSharingServicePicker` anchored to the window content view |
| Windows | Real share UI via WinRT `DataTransferManager` interop for unpackaged desktop apps (slice 15, `windows/runner/share_windows.cpp`); if it cannot be shown, fallback opens Explorer with the file selected and copies the path, and the result message says the sheet did not open |
| Linux | **No standard share sheet exists to wire** (xdg-desktop-portal has no share interface — checked slice 15; Email/OpenURI/FileTransfer are not share sheets): slice B: FileManager1.ShowItems (file selected) then portal OpenURI ask-chooser; folder+clipboard fallback only when neither answers, stated plainly |

Wired in two places:

- **Exported file**: the editor records the last completed export
  (`lastExportedFilePath`, set only after temp→final promotion);
  the app-bar Share button (disabled until an export completes)
  and the post-export snackbar Share action share that file.
- **Template file**: Templates → Your templates → **Share**
  writes the sanitised `.tongcut-template.json` (no media, no
  device paths) and shares it; Export file remains.

## Music auto-loop + beat-grid trim (`lib/editor/music_loop.dart`)

Pure grid/tiling maths + controller edits; repeats are real
timeline clips in one undoable command, so preview audio and
export mix them identically (no separate renderer looping path).

- Audio sheet Own music library: **Loop to end of timeline**
  (default on) repeats the added loop back to back until the
  timeline end or the next audio clip, last repeat trimmed to
  land exactly there; **Trim to beat grid** snaps the covered
  end down to whole beats at the track's recorded BPM.
- Selected audio/music clip: BPM slider (30–300; bundled loops
  record theirs, imported music can be set — **no beat
  detection**), **Loop to end of timeline**, **Trim to beat
  grid** (nearest whole beats, capped by the next clip and the
  known source length). Beat grid is anchored at the clip start.
- Repeats copy properties/volume but not keyframe tracks (a
  trimmed repeat could not hold them); the original keeps all.
- Runaway plans (>512 segments), unusable BPMs and locked/
  overlapping placements are refused with the reason in the
  status line; nothing is silently dropped.

## Proven (executed, exact)

Recorded in the PR from the local run + CI on the exact head
(this doc does not quote a run for another commit):
`test/share_music_loop_test.dart` (beat maths, loop planning,
controller add/loop/beat-trim/undo, next-clip stop, real-FFmpeg
preview mix non-silent in the last repeat, share channel args
per native platform, Windows/Linux fallback commands + honest
messages, missing-file refusal, last-export recording, Audio
sheet toggles, Templates Share, editor Share button) and the
updated screenshot harness. Screenshots from actual code: Audio
sheet music browser with loop/beat toggles (phone), selected
music loop controls (phone), Your templates with Share (phone),
editor (phone) — headless renders, not device screenshots.

## NOT RUN / not claimed

- Real Android chooser / iOS activity sheet / macOS sharing
  picker on devices, and any real share destination — NOT RUN
  (native code is CI compile evidence only).
- Windows WinRT share UI is wired (slice 15) but a real share
  destination on Windows hardware is NOT RUN; Linux has no
  share sheet to wire (no portal interface), folder+clipboard
  fallback only, as stated in the UI result.
- Beat *detection*, beat markers/waveform, crossfaded loop
  joins, larger music catalogue — not in this slice. Loop joins
  are butt joins of the own generated loops.
