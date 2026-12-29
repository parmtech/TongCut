# Crash reporting (opt-in, local only)

Slice 14, blueprint 9.4. Code:
`apps/tongcut/lib/settings/crash_reports.dart`, Settings →
Privacy, next-launch notice in the app shell.

## Consent model — there is no server

- **OFF by default** (`crashReporting` in
  `tongcut-settings.json`). While off, nothing is captured and
  no report file is written (tested).
- While on, uncaught errors from three hooks —
  `FlutterError.onError`, `PlatformDispatcher.onError`, and the
  root `runZonedGuarded` zone — are written to a bounded local
  log: `<settings dir>/crash-reports/` (app-support on mobile,
  beside drafts/settings; never a temp fallback — if the
  settings root cannot be resolved, capture stays off because
  consent is unknown).
- **No upload endpoint exists and there is no network code in
  this feature.** A report leaves the device only when the user
  explicitly taps **Share report** (Settings or the notice) and
  picks a destination in the OS share sheet (Windows/Linux:
  the existing folder+clipboard fallback, stated as such).
  The consent gate is therefore for *capture + share*, not for
  upload.

## What a report contains

Error type + message, stack trace, source hook, timestamp, app
version, OS name/version. **Redacted before writing:** POSIX /
Windows / `file://` paths, bare media/project filenames
(mp4/mov/jpg/png/mp3/.tongcut/…), and email addresses are
replaced (`<path>` / `<file>` / `<email>`). No project content,
clip names, captions, or media bytes are ever included.
`package:` stack locations are kept — they are TongCut code
locations, not user data.

Bounds: max 10 reports kept (oldest rotated out), each file
≤ 32 KiB (error ≤ 2k chars, stack ≤ 16k chars, hard-trimmed).

## User controls

- Settings → Privacy → **Save crash reports on this device**
  toggle (EN/PA/HI), saved-report count, **View report**
  (latest, selectable text), **Share report**, **Delete
  reports**. Turning the toggle off stops capture immediately;
  existing reports stay until deleted (the user's choice).
- After a captured crash, the next launch shows a notice
  banner: view / delete / dismiss. Dismiss keeps the report.
- Capture is fail-safe: any internal failure is swallowed;
  capturing never crashes the app itself (tested with an
  unwritable directory).

## Not done / NOT RUN

- No native (C++/Kotlin/Swift) crash capture — Dart/Flutter
  uncaught errors only. A hard native crash writes no report.
- No symbolication service, grouping, or triage backend.
- Real-device crash → relaunch → notice → share flow: NOT RUN
  (host widget/unit tests only).
