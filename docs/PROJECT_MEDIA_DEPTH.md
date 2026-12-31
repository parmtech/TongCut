# Project/media depth (slice 11) — link/copy, relink, effect plugins

Blueprint rows 1.5 (media copy-vs-link + relink missing media)
and 1.12 (effect plugin API surface). AI stays skipped (hooks
only); no landmark/beauty model is bundled by this slice.

## Link vs copy at import

- The import dialog offers **Link original** / **Copy into
  project** per import; Settings → Editing → *Imported media*
  remembers the default. Drag-drop uses the remembered choice.
- **Linked**: the project references the original path. Moving
  or deleting it makes the media *missing* until relinked.
- **Copied**: the file is copied (temp + rename) into the app
  media library beside drafts (`<app>/media/<projectId>/…`,
  user data — Settings cache-clear never touches it) and the
  project references the copy; `originalUri` records where the
  user picked it from.
- Mobile picker imports honour the same choice (slice B):
  the media-picker grid and import dialog carry Link/Copy.
  Android linked = document picker with a **persistable
  `content://` read grant**; the project references the
  original URI and a cache working copy is staged/refreshed
  only because FFmpeg needs a path (deleting the cache never
  breaks the link). iOS linked = Files document picker
  (`asCopy: false`) + **security-scoped bookmark** stored in
  the project (`linkBookmark`, additive schema v1); Photos
  cannot hand out a durable file link, so linked+gallery
  opens the Files picker and says so. If a provider refuses
  persistence/bookmarking, the import falls back to a copy
  and reports copied — never a fake link. On draft open,
  linked media re-resolve through the bridge; a broken link
  is missing media for relink.
- Every import records identity in the project: byte size,
  modification time and content hash (`sha256:` full-file up
  to 32 MiB, `sha256-sampled:` head/middle/tail windows
  above that — schemes are never compared across). Identity
  fields are additive in `.tongcut` schema v1: old projects
  load unchanged, and a project without identity serializes
  byte-identically to the pre-slice shape. No shipped
  migration was edited.

## Missing / changed media, relink/repair

- On draft open the media bin is rebuilt from the project's
  asset records (present files probed back in). Missing
  (linked or copied) and changed-on-disk (size/hash mismatch)
  files are listed in a banner + status; export is refused
  naming every file until relinked/accepted. Never a silent
  placeholder encode.
- **Relink one**: pick a replacement path; it is probed and
  validated — different media kind or too short for the clips
  that read it is refused with the reason; duration /
  dimension / hash differences warn and need explicit
  confirmation. One undoable command; all clips follow.
- **Relink all from folder**: matches by content hash, then
  name+size, then unique name. Ambiguous matches are reported
  and never guessed; unmatched/refused are listed.
- **Accept changed file**: refreshes recorded identity
  (undoable) when the user knows the file legitimately
  changed.
- Proxies generated from an old file are invalidated on
  relink/accept, never served for the replacement.

## Effect plugin API

See `docs/EFFECT_PLUGIN_API.md`. Declarative descriptors
only; the own sample plugin (`app.tongcut.sample`, Lemon glow
+ Soft vignette) is wired preview=export through the API.

## Honest limits

- Real-device import/relink (persistable grants, bookmarks,
  security-scoped paths, external storage) NOT RUN — host
  tests with real temp files + fake bridge/probe only, plus
  planner fragment asserts. Native Android/iOS code is
  CI-compile evidence only until a device run.
- Folder relink scans **recursively** (slice B, breadth-first,
  depth cap 12, file cap 2000, symlinked dirs not followed,
  cycles de-duplicated); hitting a cap is stated in the
  relink status with counts, never silent.
- Template-slot fill and bundled music/SFX/voiceover imports
  keep their existing reference recording (installed/bundled
  files); the link/copy choice applies to media import,
  drag-drop and relink.
- Legacy projects without identity: missing detection rests
  on the restore probe on open; changed detection needs
  identity, so it starts from the next import/relink.
