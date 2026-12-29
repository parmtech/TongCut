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
- Gallery/Files picker imports on Android/iOS are always
  copies: the system picker hands TongCut a copy and no
  original path exists to link. The dialog says so.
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

- Real-device import/relink (picker copies, security-scoped
  paths, external storage) NOT RUN — host tests with real
  temp files + fake probe only, plus planner fragment asserts.
- Folder relink scans one folder level (not recursive), cap
  2000 files.
- Template-slot fill and bundled music/SFX/voiceover imports
  keep their existing reference recording (installed/bundled
  files); the link/copy choice applies to media import,
  drag-drop and relink.
- Legacy projects without identity: missing detection rests
  on the restore probe on open; changed detection needs
  identity, so it starts from the next import/relink.
