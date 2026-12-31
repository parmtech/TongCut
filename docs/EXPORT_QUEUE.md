# Export queue: batch, background, cover (export-completion slice)

Blueprint §4/§5: "Export queue: background export, progress,
cancel, pause/resume jithe OS allow kare; export fail = saaf
error + retry, adhoori file gallery vich nahi" + batch export +
cover/thumbnail export. This slice wires all three into the app.

## What the user gets

- **Export sheet** (editor → Export): single export as before
  (format/tier/fps/bitrate, capability verdict), plus:
  - **Batch export** tick-boxes (1080p MP4, 720p MP4, 1080p
    H.265 MP4, 720p GIF, MP3 audio). Ticked presets queue in
    order, filenames get honest suffixes (`-1080p.mp4`,
    `-720p.mp4`, `-1080p-h265.mp4`, `-gif.gif`, `-audio.mp3`).
  - **Cover / thumbnail**: frame-time slider (preselected at the
    playhead), PNG or JPEG, size tier. The cover is one frame
    from the *exact export render graph* at that instant —
    effects, overlays, text and canvas included — so it matches
    the frame the exported video shows there.
- **Background queue**: confirming any of the three enqueues and
  returns immediately; the editor stays usable. Jobs encode
  **one at a time** (heat/memory) from a **snapshot** of the
  project + media bin taken at enqueue, so later edits do not
  change queued exports (labelled in the panel). Overall +
  per-job progress shows in the editor status bar and the
  **Export queue** panel (queue icon in the app bar, badge =
  active jobs): pause / resume / cancel per job, retry failed,
  cancel all, clear finished.
- **Pause/resume, honestly per platform**:
  - A *queued* job can be **held** before it starts on every
    platform, and released later.
  - The *running* job's encoder is really suspended
    (SIGSTOP/SIGCONT on the FFmpeg child process) on desktop
    Linux/macOS and Android. On iOS (FFmpeg runs in-process —
    no child to suspend) and Windows (no SIGSTOP) running-pause
    is refused with the reason shown; cancel still works.
- **Background keeper** while the queue is active
  (`lib/editor/export_background.dart`):
  - Android: foreground service (dataSync) + progress
    notification (`ExportForegroundService.kt`) — export
    continues with the app backgrounded/screen off.
  - iOS: `beginBackgroundTask` grace assertion only (typically
    ~30s to finish) — **not** indefinite background encoding;
    the panel label says so.
  - Desktop: no keeper needed; encodes run while TongCut is
    open (closing the app ends exports).
- **Fail closed, as before**: capability check per item before
  queueing (a refused batch item is reported by name, the rest
  still queue; duplicate output paths refused); encode to
  `<final>.part`, promote only on success with a non-empty
  output file; cancel/failure deletes the partial; gallery/
  Photos publish only after success (covers publish as photos);
  cover time outside the timeline refuses instead of clamping;
  export inputs are originals, never proxies.

## Where it lives

- `packages/tongcut_export`: PNG/JPEG cover containers
  (`ExportContainer.png/jpg`, nominal H.264 like GIF), png/mjpeg
  capability kinds, single-frame `image2` args, queue model
  pause-holds-queued (`paused-queued` history; resume of a
  never-attempted job returns to queued so `startNext` owns the
  attempt count).
- `apps/tongcut/lib/editor/export_planner.dart`:
  `coverPresetForCanvas`, `planCoverExport` (export graph +
  accurate output-side `-ss` + image tail; audio sunk in-graph
  via `anullsink`, in the pinned LGPL allowlist).
- `apps/tongcut/lib/editor/editor_controller.dart`: sequential
  queue pump, snapshot, batch/gallery enqueue, pause/resume/
  cancel/retry/clear, keeper start/update/stop.
  `exportTo`/`exportToGallery` keep their await-one-job contract.
- `apps/tongcut/lib/editor/media_gateway.dart`: `ExportRun`
  pause/resume + `pauseSupported`; process gateway SIGSTOP/
  SIGCONT (pause-before-spawn remembered; cancel continues a
  stopped process before killing). Android delegate forwards;
  iOS reports unsupported.
- `apps/tongcut/lib/editor/export_dialog.dart` (batch + cover
  sections), `export_queue_panel.dart`, editor status-bar
  pause/resume/cancel/queue controls.
- Native: Android manifest permissions + service declaration,
  `MainActivity` channel cases; iOS `IosMediaBridge`
  background-task assertion. No new assets, no AI.

## Proof (host/CI, exact tallies in the PR)

- `packages/tongcut_export` suite: cover preset/capability/args
  + held-queued pause/cancel (82/82 tests, 590 assertions; 5 new).
- `apps/tongcut/test/queue_export_test.dart`: batch sequential +
  snapshot isolation (clip deleted after enqueue, jobs still
  export), per-item refusals, hold/resume/cancel queued,
  pause/resume running, unsupported-pause refusal, cancel
  deletes partial + next runs, retry failed, cover planner args
  + range refusal, dialog batch/cover selections, queue-panel
  controls, **real-FFmpeg** batch (720p MP4 + MP3 + cover PNG +
  cover JPEG, ffprobe-verified 1280×720 png/mjpeg/h264, no
  `.part` left), **real SIGSTOP pause** (progress stalls while
  paused, resumes after SIGCONT, then cancel).
- Screenshots from code (headless widget renders, not device):
  export sheet, batch+cover sections, queue panel
  (`design_screenshots_test.dart`, opt-in capture).

## Slice B: persisted queue + pause on every platform

- The queue is **persisted** (`export-queue.json` beside the
  drafts, atomic temp+rename on every mutation): job, preset,
  project + media-bin snapshots, cover time, state/attempts.
  Queued jobs auto-resume after an app restart; held jobs stay
  held; a job running when the app died (or when the editor is
  left) restores **held/interrupted** — partial deleted,
  resume re-encodes from the start, panel says so. Failed
  retryable jobs restore; completed/cancelled are not stored.
  A corrupt manifest is quarantined (`.corrupt-<ts>`) and
  reported, never silently dropped.
- **Windows running-pause is real**: the runner suspends every
  thread of the FFmpeg child (Toolhelp + SuspendThread,
  tracked per pid so counts cannot drift) and resumes them;
  resume continues the same encode.
- **iOS running-pause is checkpoint-restart, labelled**: the
  in-process encoder cannot be suspended in place without
  freezing the app (and its scheduler threads would keep
  encoding behind a blocked report loop), so pause stops the
  encode cleanly, deletes the partial and holds the persisted
  job; resume re-encodes from the start. The panel/status say
  exactly that — progress is never claimed to continue.

## NOT RUN / honest limits

- Real-device background behaviour (Android foreground service
  with screen off, iOS grace expiry, notification permission
  denial, OEM battery killers) — **NOT RUN**, device layer
  baad vich. The keeper is best-effort: if the OS refuses it,
  the export still runs in-app and is never failed by it.
- Leaving the editor / closing the app stops the encoder;
  the persisted queue survives and resumes as above (running
  job checkpoint-held). It is still not a cross-project
  background service that encodes while the app is closed.
- One encode at a time by design (no parallel batch encodes).
- Cover time is export time: with transitions, export time is
  shorter than timeline time by the transition overlaps (same
  mapping the exported video uses).
- Audio-only exports still composite then sink the video graph
  (pre-existing inefficiency, unchanged).
