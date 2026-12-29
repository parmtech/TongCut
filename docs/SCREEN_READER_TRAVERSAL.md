# TongCut — screen-reader traversal checklist

Status: **NOT RUN on every platform (device traversal).** Slice 13
landed the code side: localised semantics/tooltip labels on icon-only
controls, heading semantics on screen/section titles, slider
semantic formatters, timeline clip/marker semantics, 48dp targets
and keyboard focus traversal (host widget tests). This is the executable
checklist for the `screen_reader` line of docs/DEVICE_SMOKE.md;
design rules and contrast math live in docs/ACCESSIBILITY.md.
A traversal is proven only by a recorded run (reader + version,
device, build, controls reached/unreachable, verbatim wrong
labels) in a validated smoke record. Do not claim accessibility
conformance from this document.

Readers: TalkBack (Android), VoiceOver (iPhone/iPad/Mac),
Narrator + NVDA (Windows), Orca (Linux). Run in English first,
then Punjabi and Hindi UI locales — labels must come from
`tongcut_l10n` and a spoken label must contain its visible label
(voice control: "tap Export" works in all three locales).

## How to traverse

- Move focus one stop at a time in reading order (swipe right /
  VO+Right / Tab+arrows per reader); then traverse backwards.
  Record every stop: label, role, state, value. Note duplicates,
  decorative stops, focus traps, and unreachable controls.
- Activate every control from the reader (double-tap / VO+Space /
  Enter), not by touch/mouse, at least once.
- Repeat the home + editor pass at largest text size.

## Per-screen stops (expected; record reality)

### Home
- [ ] App title/heading announced as heading; Settings button
      labelled (not "button" alone); New project / create action;
      each existing project (name, date/duration if shown);
      empty-state text readable; no decorative thumbnail stops.

### Editor — top bar & preview
- [ ] Back, Import media, Add sample clip, Undo, Redo — each
      labelled, Undo/Redo disabled state announced when empty.
- [ ] Preview region announces what it is (clip name / no-frame
      honest state), never silent; Play/Pause label flips with
      state and the change is announced.
- [ ] Playhead position readable and movable without sight
      (stepper/keys); current time + total duration announced.

### Editor — timeline
- [ ] Clips traversable in time order, each announcing type,
      position/duration, selected state; selection change and
      selected-clip count announced.
- [ ] Track mute/lock toggles labelled with state; split at
      playhead, trim (numeric/stepper, not drag-only), reorder/
      move via menu actions — all reachable and operable.
- [ ] Zoom in/out buttons exist (pinch is never the only way).

### Editor — tools, sliders, dialogs
- [ ] Filter presets, text, beauty, adjust, speed, volume:
      name + current value + range announced; adjustable in
      discrete reader steps (increment/decrement), not drag-only.
- [ ] Export dialog: preset/resolution choices, capability
      warnings read aloud, progress announced (percent), cancel
      reachable, completion/failure announced via live region.
- [ ] Every dialog: focus moves in on open, is trapped while
      open, returns to the invoking control on close; errors pair
      icon + text and are announced, not colour-only.

### Async + state announcements
- [ ] Import success/rejection, export progress/complete/failed,
      autosave/recovery, playing→paused, muted, filter applied —
      each announced without moving focus unexpectedly.

## Pass criteria (all must hold; else fail with the list)

1. Every interactive control reachable in logical order, exactly
   once, with a correct label/role/state/value in EN, PA and HI.
2. No focus trap, no silent preview, no gesture-only edit action.
3. Timeline fully operable clip-by-clip; dialogs return focus.
4. Async outcomes announced; selected/active never colour-alone.

Record template (paste into the smoke record evidence / issue):
reader+version, device, OS, build+commit, locale, screens covered,
unreachable controls, wrong/duplicate labels verbatim, verdict.
