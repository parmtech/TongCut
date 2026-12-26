# L2 — Home drafts, templates, photo entry

Worker L2, branch `feat/l2-home-drafts-templates`, base main
`39e97bf3`. Own code/assets only; AI skipped; no other editor's
code/assets. `editor_screen.dart` was **not** edited (L1 owns it):
the editor is opened through its existing injected-controller
parameter, and autosave listens to that controller from home.

## What was built

- **Real draft persistence** (`apps/tongcut/lib/home/draft_store.dart`):
  drafts are `.tongcut` files (core schema v1 via `TongcutFormat`)
  in `$TONGCUT_DRAFTS_DIR`, else `$HOME/.tongcut/drafts`, else
  `<systemTemp>/tongcut/drafts`. Explicit saves are atomic
  (temp file + rename). Home lists real drafts (name, canvas,
  duration, clip count, edited time), opens them in the editor,
  and supports rename / duplicate / delete. Corrupt draft files are
  surfaced with their parse error and a delete action — never
  hidden or half-loaded. New projects and template projects are
  saved **before** the editor opens.
- **Autosave + crash recovery** (core `AutosavePolicy` /
  `AutosaveSnapshot`): while the editor is open, every project
  change feeds a debounced autosaver (2 s quiet) writing
  `<id>.autosave.json` with the core checksum. Returning home
  writes an explicit save and clears the snapshot. On launch, an
  intact autosave newer than the explicit save (or with no explicit
  save — crash before first save) is offered as a recovery banner
  (Restore / Discard). Corrupt snapshots are reported, never
  offered.
- **Templates screen** (`templates_screen.dart` +
  `home/template_catalog.dart`): the K4 own starter pack's 8
  templates, parsed through the K4 `TemplateDef` model
  (`tongcut_assets`, now an app dependency). The app bundles
  byte-identical copies of the template/filter JSON under
  `apps/tongcut/assets/starter/`; a test asserts byte-identity
  against canonical repo-root `assets/starter/` so copies cannot
  drift silently. "Use template" instantiates a real draft:
  canvas from the template ratio, placeholder slot clips (no
  media, `templatePlaceholder: true`, transition-in + filter id in
  clip properties), sequential text-slot clips — saved, then
  opened in the editor.
- **Photo editor entry** (`photo_screen.dart`): wired to the real
  `PhotoEditSession` model (tongcut_beauty). Load an image by path
  (decoded for true pixel size), crop aspects via `withAspect` /
  `cropForAspect`, quarter-turn rotate, flip, K4 own filter
  choices + strength, beauty strengths, text/sticker overlay
  records, collage layout math (`collageLayout`), and save/reload
  of the session JSON (`<name>.photo.json` in the drafts dir).

## Honest limits

- Mobile drafts root: at L2 Android/iOS fell back to the temp
  path; **superseded by M2** (app-support drafts via the platform
  channel, no temp fallback — docs/M2_MOBILE_DRAFTS_PHOTO_EXPORT.md).
  Desktop (`$HOME/.tongcut/drafts`) is real and persistent.
  **Device persistence NOT RUN.**
- Photo preview colour is an approximation of the filter preset
  (saturation matrix + channel shifts; gamma/hue not modelled).
  Beauty strengths are recorded, not rendered (no landmark model
  chosen). Sticker artwork is not drawn (own-pack ids recorded).
  Photo export/render was not wired at L2; **wired in M2** (PNG
  render + gallery publish, beauty/sticker warnings).
- Template placeholder slots carry no media; filling a slot with
  imported media in the editor is existing editor import, not a
  slot-targeted flow yet.
- Settings remains an honest "coming in S17" placeholder.

## Proven (local Linux, Flutter from `~/workspace/tools/flutter`)

- `flutter analyze`: 1 pre-existing info in
  `lib/editor/editor_controller.dart:718`
  (`use_null_aware_elements`, untouched by L2); no new issues.
- `flutter test` (full app suite): **87/87 PASS, 0 fail, 0 skip**,
  including 22 new L2 tests (`test/draft_store_test.dart` 11,
  `test/home_templates_photo_test.dart` 11): save/load round-trip,
  corrupt reporting, rename/duplicate/delete, id path-escape
  guard, autosave recovery (newer + orphan), corrupt autosave,
  debounced autosaver, photo-session round-trip, bundled-asset
  byte-identity vs K4 pack, rootBundle load of 8 templates +
  12 filters, template instantiation, home draft open/save,
  recovery banner, templates UI → draft + editor, photo
  load/crop/filter/save, missing-image honesty.
- `widget_test.dart` templates expectation updated from the old
  "coming in S16" placeholder to the real templates screen.

## NOT RUN

Real-device draft persistence/recovery (Android/iOS/desktop
builds), mobile app-support directory, photo export/render,
beauty rendering, sticker artwork rendering, slot-targeted media
fill, screen-reader traversal of the new screens, signed builds.
