# Desktop / tablet input (slice 8)

Blueprint §6, tally rows 1.14/1.15. Own code/assets only; AI
skipped; beauty landmark model untouched (approval still the
owner's). Every shortcut/menu entry drives the same editor
actions as the touch UI — there is no parallel input model, and
edits stay undoable through the same commands.

## Keyboard shortcuts

One catalogue (`lib/editor/desktop_input.dart`,
`editorShortcuts`) feeds the Shortcuts/Actions map, both menu
bars and the `?` help dialog, so labels and bindings cannot
drift. Ctrl and Cmd variants are both bound (Windows/Linux/
Android tablets and macOS/iPad hardware keyboards alike).

| Keys | Action |
|---|---|
| Ctrl/Cmd+Z, Ctrl/Cmd+Shift+Z (or Ctrl/Cmd+Y) | Undo / redo |
| Ctrl/Cmd+O, Ctrl/Cmd+E, Ctrl/Cmd+S | Import / export / save-as-template |
| Space or K | Play / pause |
| J / L, ← / →, Home / End | Seek ∓5s, frame step, start/end |
| S | Split selected clip at playhead |
| Ctrl/Cmd+D, Delete, Shift+Delete | Duplicate / delete / ripple-delete |
| M, [ , ] | Add marker, previous/next marker |
| ↑ / ↓ | Select previous/next clip (playhead follows) |
| + / −, Ctrl/Cmd+0 | Timeline zoom in/out/reset (same value as the slider) |
| ? | Shortcut help dialog |

Text fields keep their own keys: the focused field handles
characters (and its own Ctrl+Z) before events reach the editor
map, and dialogs live in a different route.

## Menus

File / Edit / Playback / View groups are built once
(`_menuGroups`) and rendered as the **native macOS menu bar**
(`PlatformMenuBar`, Cmd shortcuts shown) or as an **in-app
`MenuBar`** on Windows/Linux/tablet layouts. Enabled state is
live (Undo/Redo, clip actions, import-while-busy, save-template
availability). View toggles the media-bin panel and inspector.

## Drag-drop

- **OS files → editor.** Own method channel
  `au.parmtech.tongcut/file_drop` (no third-party drop package),
  thin native receiver per platform:
  - macOS: window drag destination; dropped files are copied
    into app-support `imports/` (sandbox-safe real paths).
  - Windows: OLE `IDropTarget` on the Flutter view (`CF_HDROP`).
  - Linux: Gtk drag destination (`text/uri-list`) on the view.
  - iOS/iPad: `UIDropInteraction`; items copied into
    app-private `imports/` inside the load completion.
  - Android: drag listener with `requestDragAndDropPermissions`;
    content copied into app-private imports.
  - Dart validates the payload (string paths only, deduped,
    hard cap 64 per drop, native copy failures counted), shows
    a drop overlay while a drag hovers where the platform
    reports it, and imports through the exact probe/validate
    path as picked files. The status summary states imported
    and refused counts; refused files are named by their
    per-file reason, never silently dropped.
- **Media bin → timeline.** Long-press-drag a bin item (panel,
  tablet Media tab, or phone/tablet strip) onto a lane: the
  clip is placed at the drop time on that lane, undoable.
  Wrong lane kind, locked lane, or an occupied span is refused
  with the reason and the project is untouched. Tap still adds
  at the timeline end; the bin panel menu also offers
  replace-selected-clip-media.

## Inspector / media-bin panels

- Desktop: media-bin panel left (kind, duration, import,
  drag source, add/replace menu, honest empty state naming
  drag-drop), preview/timeline centre, inspector right.
- Tablet: tabbed side panel — Tools / Media / Inspect.
- Inspector properties are editable: volume and opacity
  sliders commit one undoable edit on release through the same
  controller setters the sheets use, plus Split / Duplicate /
  Delete / Ripple-delete buttons and the existing
  filter/beauty/keyframe summary.

## Stylus / Pencil

Pointer-kind handling on the timeline (`StylusPointerInfo`):

- Hover (mouse/stylus/trackpad) shows a hover line + time.
- Light stylus pressure (< 35% of the reported range) is a
  fine-trim mode: drag delta accumulates at quarter speed for
  frame-accurate move/trim; firm stylus, touch and mouse stay
  1:1 exactly as before.
- Palm rejection: touch pointers landing while a stylus is
  down are ignored on clips and the ruler.
- Barrel/side button on a clip opens clip actions instead of
  starting a drag.
- Tilt/orientation are read and exposed; no tilt-driven edit
  is claimed.

## Verification / NOT RUN

- Headless widget/unit tests (`test/desktop_input_test.dart`):
  catalogue completeness, payload validation, dropped-import
  summary, placement refusals, shortcuts driving the real
  editor, in-app + native menu paths, panels, bin drag to
  lane, synthetic stylus hover/fine-trim/palm rejection.
- Headless code renders (design screenshots harness, labelled
  synthetic): desktop editor, tablet editor, shortcuts help.
- **NOT RUN:** real Pencil/S Pen hardware, real OS drag-drop
  on any platform, macOS sandbox copy behaviour, iPad
  multi-window drag, hardware keyboards — device layer, baad
  vich. CI builds prove the native receivers compile; they do
  not prove a drop lands on a real machine.
