# Music browser/bundling + save-own-template

Base: main `cbe3794f` (SVG shape-sticker rendering, PR #113).
AI untouched. Own generated music only; no third-party music,
templates or assets.

## Bundled own music browser

The starter pack's 4 own generated loops (Festival Pulse 124 BPM,
Matte Morning 96, Night Drive 112, River Calm 72; 4 s, 22.05 kHz
mono WAV, generated in-house by `assets/starter/generate_assets.py`,
MIT licence record per track in `assets/starter/manifest.json` —
creator TongCut (Parmtech), redistribution in app + use in user
exports + commercial use allowed, perpetual) are now bundled
byte-identical in the app (`apps/tongcut/assets/starter/music/`,
declared in pubspec; all 148 pack assets bundled, drift-checked by
`test/asset_pack_test.dart`).

Audio sheet gains **Own music library**
(`lib/editor/music_library.dart` + `tool_sheets.dart`):

- Catalogue is read from the validated licence manifest; a track
  is offered only when its licence record is complete and allows
  redistribution + export use.
- Preview play/stop per loop through the existing preview-audio
  player (Android MediaPlayer / iOS+macOS AVAudioPlayer / desktop
  OS player); the file is installed first to `music/` beside the
  drafts directory.
- Install verifies bundled size + SHA-256 against the manifest and
  the WAV header (PCM, sample rate/channels/duration) against the
  manifest metadata, failing closed — a tampered/mismatched asset
  is never previewed or added. A corrupted installed copy is
  rewritten on next install.
- **Add** places the loop at the playhead on the audio track as a
  music-role clip (`bundledMusicId`/`audioRole: music` recorded,
  one undoable command), entering the media bin + project media
  like imported audio, so preview mix and export include it with
  the same EQ/fade/ducking rules. One loop is 4 s. (Superseded:
  auto-loop to timeline end + beat-grid trim landed in the
  share/loop slice — docs/SHARE_MUSIC_LOOP.md.)

## Save own template + share/export file

`lib/home/user_template.dart` + DraftStore template storage
(`templates/<id>.tongcut-template.json` beside the drafts):

- **Save as template** from the editor app bar (current project)
  or a draft's home-screen menu, with a name dialog.
- The snapshot is sanitised: user-media clips become placeholder
  slots (timing/grades/keyframes/text/stickers/captions/effects/
  transitions kept, media removed), path/uri/file clip properties
  are stripped, and bundled own-music clips keep a
  `bundled-music:<manifest-id>` reference. A template file
  therefore contains **no user media and no device paths**.
- Templates screen gains **Your templates**: list (canvas,
  duration, clips, media slots), **Use** (instantiates a fresh
  saved draft and opens it; referenced loops are re-installed from
  the bundle and re-pointed, a missing loop keeps its bundle
  reference so missing media is surfaced), **Export file** (writes
  the shareable `.tongcut-template.json` to the home directory and
  shows the path), **Import file** (by path; unsupported versions
  and snapshots smuggling non-bundled media references are
  refused), **Delete**. Importing never overwrites an existing
  template (new id assigned).
- At this slice there was no native share sheet, so sharing was
  the exported file itself. (Superseded: native share sheet on
  Android/iOS/macOS + honest Windows/Linux fallback landed in
  the share/loop slice — docs/SHARE_MUSIC_LOOP.md.)

## Proven (executed, exact)

Recorded in the PR from the local run + CI on the exact head
(this doc does not quote a run for another commit):
`test/music_templates_test.dart` (catalogue/licence, install
verification + tamper refusal, add-to-timeline + preview-plan +
undo, real-FFmpeg non-silent rendered mix, Audio-sheet
preview/add widget flow, template sanitising/no-paths,
instantiate, export/import round-trip + smuggled-path refusal,
Templates-screen own-template widget) and the updated
`test/asset_pack_test.dart` (148/148 bundled incl. music).
Screenshots from actual code: Audio sheet music browser (phone),
Your templates (phone + desktop), captured headlessly.

## NOT RUN / not claimed

- Real-device music preview playback, add/export audibility, and
  template save/use/import on Android/iOS/desktop devices — NOT
  RUN (host/CI evidence only).
- Native share sheet, automatic music looping to timeline
  length and beat-grid trim were not in this slice (landed
  later, docs/SHARE_MUSIC_LOOP.md; device share NOT RUN there).
  Beat detection and a larger music catalogue remain not done.
