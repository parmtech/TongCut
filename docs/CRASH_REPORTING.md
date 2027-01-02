# Crash reporting (opt-in, local only)

Slice 14 + C + K, blueprint 9.4. Code:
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

## Grouping, dedupe, symbolication-ready format (slice K)

Format v2 (v1 files still parse; fingerprint/frames recomputed):

- **Fingerprint/grouping is local and deterministic**:
  `crashFingerprint` = FNV-1a over the normalised error (hex
  addresses and long digit runs collapsed) + top-5 frame
  signatures. Source hook, timestamp, OS and app version are
  excluded, so the same crash via different hooks groups
  together. `CrashReportStore.groups()` is the whole grouping
  backend — there is still no server, no upload, no triage
  service.
- **Dedupe**: a repeat of a stored fingerprint writes no new
  file; it increments `occurrences`, refreshes `lastSeen`, and
  re-arms the next-launch notice. The 10-report bound therefore
  bounds distinct crashes. Settings → Privacy and the notice
  banner show distinct-crash and total-occurrence counts; the
  report text shows group id + seen count + first/last seen.
- **Symbolication-ready**: every report carries `buildId`
  (`--dart-define=TONGCUT_BUILD_ID=<commit-or-build>` in
  CI/release builds; otherwise `tongcut-<version>-<abi>`, which
  cannot distinguish two builds of one version), `abi`, and
  structured `frames[]`. Native frames are `module + offset`
  (PC relative to module load base, ASLR-independent); Dart
  frames are symbol + `package:` location; Apple NSException
  call-stack lines and Java frames are parsed too. Offline
  symbolication = match `buildId` to the archived dSYM / ELF
  symbols / Dart snapshot for that build and resolve
  module+offset. **Gap**: no symbol archive is produced or
  retained by CI yet, so symbolication is format-ready, not
  operational, until release builds archive symbols per buildId.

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

## Native capture (slice C, 9.4)

Under the same consent: Dart arms the platform runner via
`au.parmtech.tongcut/native_crash` (`lib/settings/native_crash.dart`)
only while the toggle is on. Android captures uncaught
Kotlin/Java exceptions; Linux/macOS/iOS capture POSIX signals
(Apple also NSExceptions); Windows captures SEH exceptions.
Handlers write one bounded raw `native-crash-*.txt` file and
re-raise/chain so OS crash behaviour is unchanged. Next launch
ingests it redacted/bounded as source `native` (notice shown),
deletes the raw file, or deletes it uncaptured if consent is
off.

Slice K: Android NDK signal capture ships
(`android/app/src/main/cpp/tongcut_crash.cpp` →
`libtongcut_crash.so`, armed only under the same consent, guarded
load so Java capture still works if the .so is absent).
Android/Linux handlers emit `signal=`, `fault=0x…` and
`frame=<module>+0x<offset>` (module table parsed from
`/proc/self/maps` at arm time; the handler itself uses only
async-signal-safe calls); Windows emits `fault=` +
`frame=<module>+0x<offset>` from the SEH exception address.
Apple signal capture records kind/signal only (no fault/frame —
Swift signal-handler limits); NSExceptions carry call-stack
symbols. One native frame (the faulting PC) is captured, not a
full unwind — no minidump.

## Not done / NOT RUN

- No symbolication service, minidumps, or triage backend;
  grouping/dedupe is local only (above). No per-build symbol
  archive is retained yet, so module+offset frames cannot be
  resolved until release builds archive symbols by buildId.
- Apple signal crashes carry no fault address/frame; native
  capture is one faulting-PC frame, not a full stack unwind.
- Real-device crash → relaunch → notice → share flow: NOT RUN
  (host/unit tests + CI builds only). Android NDK handler is
  compile/packaging evidence only until an emulator/device
  signal-crash run is recorded.
