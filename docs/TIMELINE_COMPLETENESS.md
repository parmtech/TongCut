# Timeline completeness — ripple/duplicate/replace/freeze/reverse/markers

Status: implemented on branch `feat/timeline-completeness` (this PR).
Device behaviour NOT RUN; evidence is host/CI tests + headless
renders from actual code, as recorded in `docs/STATUS.md`.

Owner priority (2026-12-27): a 100% working version first;
template expansion (10,000+) later. This slice closes the
timeline-completeness item that headed the codeable burn-down in
`docs/STATUS.md`.

## Audit first (what already existed)

Core already had: `removeClip(ripple:)`, `duplicateClip`
(non-ripple; refused on a packed track), `replaceClipMedia`,
marker add/remove + snap points, split (verified, incl. freeze),
`Clip.reversed`/`freezeFrame` model flags, preview-audio
`areverse`/freeze-silence, and `reverse`/`areverse` in the pinned
FFmpeg filter allowlist. Missing/broken: any UI, ripple trim,
ripple duplicate, marker rename/jump, freeze/reverse export
(base graph ignored `reversed`; freeze read moving video for the
clip duration and played its audio), reversed split/trim source
windows, preview-still source mapping for reverse/freeze, and a
preview-audio reversed-seek segment bug (seeking into a reversed
clip took the wrong segment; fixed with a regression test).

## What shipped

- **Core** (`tongcut_core`): ripple trim start (anchored start,
  following clips shift) / trim end; ripple duplicate (insert +
  shift); `replaceClipMedia` label; `setClipReversed` /
  `setClipFreezeFrame` (media-only, mutually exclusive — freezing
  clears reverse, reversing a freeze is refused); marker
  `updateMarker` + `nextMarker`/`previousMarker`; reversed
  split/trim keep the source window actually shown. Commands:
  ripple flags on trim/duplicate, `ReplaceClipMediaCommand`,
  `SetClipReversedCommand`, `SetClipFreezeFrameCommand`,
  `Add/Update/RemoveMarkerCommand`. Every op is one undoable
  command in the editor.
- **Render graph** (`tongcut_render`): `SourceClip.reversed` /
  `freezeFrame` in the one preview=export graph (hash-visible).
  Compiler emits `reverse`/`areverse`, or one trimmed frame
  `loop`-held for the timeline duration with silent audio
  (`volume=0,apad,atrim`). Reversed+freeze graphs are refused in
  validation; reverse carries a memory-buffering warning.
- **Export planner**: base, overlay and audio-mix paths all honour
  reverse/freeze identically; variable speed curve + reverse is
  refused (preview cannot map it exactly), constant speed +
  reverse works; reversed clips over 30 s warn that FFmpeg
  buffers the whole clip in memory.
- **FFmpeg pin**: `loop` (native LGPL) added to the filter
  allowlist in `native/ffmpeg/scripts/common.sh`, with
  `CONFIG_LOOP_FILTER`/`CONFIG_REVERSE_FILTER`/
  `CONFIG_AREVERSE_FILTER` configure asserts. All platform build
  scripts source `common.sh`, so one change covers every build.
  Bundled binaries pick it up on their next CI rebuild — a
  freeze export on a stale bundled build without `loop` would
  fail inside FFmpeg, not silently mis-render.
- **Preview**: still-frame source instant is one shared mapping
  (`EditorController.sourceInstantAt`: speed curve / reverse /
  freeze), also used by freeze-at-playhead. Reverse/freeze are
  never visual-identity, so the decoder texture is not used for
  them; the labelled FFmpeg-still path shows the exact frame.
  Preview audio already reversed/silenced; its seek segment is
  fixed.
- **UI**: timeline action row (Ripple trim toggle affecting trim
  drags, Duplicate, Ripple delete, Reverse/Un-reverse,
  Freeze/Unfreeze, Marker add with name dialog, Prev/Next
  marker, Clip sheet), marker chips (tap = jump, edit = rename/
  delete dialog) + ruler ticks, reversed/freeze clip badges and
  semantics. Clip sheet: duplicate, ripple delete, delete-keep-
  gap, reverse, freeze at playhead, replace media from the bin,
  markers add/name/jump/delete. Matte Lemon `#E8E277` on carbon.
- **Replace media** keeps timing, speed, keyframes, properties
  (effects) and base values; refuses honestly (status reason,
  project unchanged) when the asset is missing from the bin, the
  wrong kind for the track (audio-only into video, no-audio into
  audio), the clip is generated, or the new media is shorter
  than the clip's source window. No silent clamp.
- **Fail closed**: reverse/freeze on a still image or missing
  (broken-link) media refused; freeze with the playhead outside
  the clip refused; empty marker names refused.

## Honest limits / NOT RUN

- Reverse buffers the whole trimmed window in memory (FFmpeg
  `reverse`); no chunked reverse yet — long/4K clips are heavy,
  warned in UI status and export warnings (>30 s).
- Variable speed curve + reverse: refused, not approximated.
- Preview of reverse/freeze is still-based (exact frame, labelled);
  there is no live reversed/frozen playback surface yet.
- Markers are timeline-absolute: ripple edits do not move them.
- Ripple trim/delete/duplicate shift only the same track;
  other tracks (text/audio/overlay) do not follow.
- Real-device behaviour, bundled-FFmpeg `loop` rebuild proof on
  device, and screen-reader traversal of the new controls:
  NOT RUN.
