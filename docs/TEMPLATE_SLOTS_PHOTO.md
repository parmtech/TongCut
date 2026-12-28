# Template media slots + photo collage/background blur (slice 7)

Blueprint tally rows 8.2 (template media slots), 8.7 (photo
collage), 8.8 (photo background blur). Own code/assets only; AI
skipped; real-device runs NOT RUN.

## Template media slots

- Starter-pack templates and save-own templates instantiate slot
  clips carrying `templateSlot` (index) and, while empty,
  `templatePlaceholder: true` with no mediaId
  (`lib/editor/template_slots.dart` is the one definition).
- Editor > Templates opens the slot sheet
  (`lib/editor/template_slot_sheet.dart`): fill each slot from
  the media bin, a file path, or the system picker (Android/iOS);
  replace it; trim which part of the source fills the slot
  (source-in) and how long the slot runs (later clips on every
  track ripple, so template text/audio stay in sync); preview
  the slot; clear it back to a placeholder. Every action is one
  undoable command through `EditorController`
  (`fillTemplateSlot` / `clearTemplateSlot` /
  `trimTemplateSlot` / `importIntoTemplateSlot[FromPicker]`).
- On first fill the template's recorded own-pack filter grade
  and slot transition-in apply for real — the same render graph
  / xfade export compiles, so preview = export. A grade the user
  already set and an existing transition are never overwritten.
- Refusals are honest and leave the project untouched: non-slot
  clip, missing bin media, audio into a visual slot, media too
  short for the slot, source window past the media end.
- Export refuses by name while any slot is empty
  (`planExport`): "Template Slot 1, Slot 2 are empty…" — never a
  fake placeholder burned into the export.

## Photo collage

- `PhotoEditSession.collageImageRefs` (extra photos after the
  main one, 9 total max) + `collageStyle`
  (grid/row/column/heroLeft), recorded in the session JSON
  (older sessions without the fields still load).
- Photo editor: add real photos by path (must exist and decode),
  remove per photo, choose the style. Preview cells use the
  exact `collageLayout` geometry (gap/padding 0.02) photo export
  renders; each cell is cover-cropped from its real image and
  the chosen filter applies to every cell.
- A collage photo that cannot be read/decoded fails the export
  closed by name. Rotate/flip and background blur apply to the
  single-photo render only; exporting a collage with them set
  warns instead of silently dropping them.

## Photo background blur

- `PhotoEditSession.backgroundBlurSigma` (0 = off, max 50).
  Classic fill blur, no AI segmentation: the sharp photo is
  fitted inside the chosen aspect canvas and a blurred
  cover-fill of the same photo shows in the margins. With blur
  on, the aspect is the canvas (the photo stays uncropped);
  aspect `original` shows no margin and the UI says so.
- Preview (`ImageFiltered` blur, sigma scaled to preview
  pixels) and PNG export (`dart:ui` image-filter layer) render
  the same composition.

## Verification

`apps/tongcut/test/template_slots_photo_test.dart` (11 tests):
slot fill/grade/transition/replace/clear/undo, refusals, trim +
ripple sync, empty-slot export refusal by name, starter +
user-template slot addressing, slot-sheet widget, session JSON
round-trip + old-JSON load, collage pixel proof + fail-closed
missing photo, background-blur pixel proof (sharp centre,
blurred margins), photo-screen controls, and a real-FFmpeg
export of three filled slots (red/blue/green frames + xfade
mix). Screenshots from actual code:
`tongcut-template-slots-phone-from-code.png`,
`tongcut-photo-collage-phone-from-code.png` (headless renders,
synthetic media labelled; not device screenshots). Device
picker/gallery behaviour NOT RUN.
