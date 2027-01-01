# TongCut Accessibility Checklist (S17)

Status: **code-complete; device verification NOT RUN.**
Semantics labels, 48dp touch targets, large-text (2x) widget tests,
contrast fixes and keyboard focus traversal are implemented and
host-tested (`apps/tongcut/test/l10n_a11y_test.dart`), plus slice D
automated semantics-tree traversal
(`apps/tongcut/test/semantics_traversal_test.dart`: home, editor,
templates incl. search, settings, photo, and Punjabi home — every
tappable semantics node must announce a label, headings must exist,
no missing-string markers). That traversal found and fixed real
gaps: the icon-only add-clip and prev/next-marker nodes, settings
switch nodes, and the editor project-name heading squeezed out by
the phone action row. Automated traversal is host evidence only. Screen-reader
traversal on real Android / iPhone / Windows / Mac / Linux builds with
TalkBack, VoiceOver and desktop screen readers is **NOT RUN**; do not
claim accessibility conformance from this document alone.

Companion code: `packages/tongcut_l10n` — the original 82-key catalog
plus the full UI catalog (1,920 English source templates, each with
Punjabi (Gurmukhi) and Hindi (Devanagari) translations, slice 13).
Every visible label, tooltip, semantics label, controller status line
and built-in preset/track/asset name resolves through it; a missing
entry renders an honest `⟦?⟧` marker in PA/HI mode, never silent
English, and the coverage scan test fails. Remaining English by
design: user-typed names/content, licence notices (legal text),
example file paths and sample caption content in hints, format/
technical tokens (MP4, LUFS, BPM, LUT), and technical argument text
inside translated status frames (file names, FFmpeg reasons).
Native-speaker review of the translations is **NOT RUN** (external
gate).

## 1. Colour and contrast (computed)

Brand colour: **Matte Lemon `#E8E277`**. "Carbon" is adopted here as the
dark surface token **`#121212`** (no carbon token existed in earlier
slices; if the design token changes, recompute this table before shipping).

Ratios computed with the WCAG 2.x relative-luminance formula
(sRGB channel linearisation, `L = 0.2126R + 0.7152G + 0.0722B`,
ratio `= (L1 + 0.05) / (L2 + 0.05)`). Thresholds: AA normal text 4.5:1,
AA large text (≥ 18 pt, or 14 pt bold) 3:1, AAA normal text 7:1,
non-text UI components / focus indicators 3:1 (WCAG 2.2 §1.4.11).

| Foreground | Background | Ratio | AA normal | AA large | AAA normal | Use |
|---|---|---:|---|---|---|---|
| Matte Lemon `#E8E277` | Carbon `#121212` | **13.90:1** | Pass | Pass | Pass | Primary accent text/icons on carbon |
| Carbon `#121212` | Matte Lemon `#E8E277` | **13.90:1** | Pass | Pass | Pass | Text on lemon buttons/chips (preferred pairing) |
| White `#FFFFFF` | Carbon `#121212` | 18.73:1 | Pass | Pass | Pass | Primary body text on carbon |
| `#BDBDBD` | Carbon `#121212` | 9.97:1 | Pass | Pass | Pass | Secondary text on carbon |
| `#9E9E9E` | Carbon `#121212` | 6.99:1 | Pass | Pass | **Fail** (just under 7:1) | Tertiary text only; never claim AAA |
| `#757575` | Carbon `#121212` | 4.07:1 | **Fail** | Pass | Fail | Large text / disabled only — not body text |
| Matte Lemon `#E8E277` | Black `#000000` | 15.58:1 | Pass | Pass | Pass | Accent on pure-black surfaces |
| Matte Lemon `#E8E277` | `#1C1C1E` | 12.62:1 | Pass | Pass | Pass | Accent on raised dark surface |
| Matte Lemon `#E8E277` | `#242424` | 11.51:1 | Pass | Pass | Pass | Accent on card/sheet surface |
| Matte Lemon `#E8E277` | `#2C2C2C` | 10.36:1 | Pass | Pass | Pass | Accent on lightest dark surface |
| Matte Lemon `#E8E277` | White `#FFFFFF` | **1.35:1** | **Fail** | **Fail** | **Fail** | **Never** lemon text/icons on white or light backgrounds |

Derived minimums on carbon `#121212` (neutral grey foreground):
`#7D7D7D` is the lightest grey that still passes AA normal text (4.55:1);
`#9F9F9F` is the lightest grey that passes AAA normal text (7.08:1).
Anything darker than `#7D7D7D` on carbon is decorative/disabled only.

Checklist:

- [ ] Lemon is used on carbon/dark surfaces, or carbon text is used on
      lemon fills. Lemon-on-white (1.35:1) appears nowhere, including
      icons, chart lines, timeline markers on light thumbnails, and
      light-mode surfaces.
- [ ] Focus indicator is a visible outline (e.g. 2 px Matte Lemon on
      carbon, 13.90:1, well above the 3:1 non-text minimum) plus an
      offset/gap so it is not confused with a selected-state fill.
- [ ] Selected/active state is never colour alone: pair lemon fill with
      a checkmark, underline, bold label, or shape change (timeline clip
      selection, active tool, chosen filter/beauty preset).
- [ ] Error/warning/success states pair colour with icon + text from the
      l10n catalog; colour-blind-safe distinction does not rely on
      red-vs-green.
- [ ] Text over video/photos (preview overlays, captions, stickers) has
      a scrim or solid background guaranteeing the ratios above against
      any frame; contrast is checked against the brightest frame, not an
      average.
- [ ] Disabled controls are exempt from contrast minimums but must still
      be identifiable as disabled by more than low contrast (and, where
      possible, explain why via a hint).

## 2. Screen-reader traversal plan

Target readers: TalkBack (Android), VoiceOver (iPhone/Mac), NVDA/JAWS
(Windows), Orca (Linux). Labels come from `tongcut_l10n` in the active
locale; a control's spoken label must contain its visible label so voice
control ("tap Export") works in English, Punjabi and Hindi.

### General rules

- [ ] Traversal order matches visual/logical order on every screen;
      no focus traps, no unreachable controls, no duplicate stops for
      decorative elements (thumbnails, dividers, brand marks are
      decorative unless they carry information).
- [ ] Every icon-only button has a catalog label (e.g. play/pause,
      split, trim, undo, redo, close, back); state changes are announced
      (playing → paused, muted, selected clip count via
      `clipsSelected`, export progress via `exportingPercent`,
      completion via `exportComplete`).
- [ ] Headings/landmarks structure each screen (home, editor, export,
      settings) so heading navigation works; dialogs move focus in,
      trap it while open, and return it to the invoking control.
- [ ] Sliders (volume, speed, beauty strength, adjust) expose name,
      current value and range, and are adjustable in discrete steps
      with screen-reader increment/decrement — not drag-only.
- [ ] Gesture-only editing has a non-gesture equivalent: split at
      playhead, trim by numeric/stepper input, reorder/move clip via
      menu actions, pinch-zoom canvas via zoom buttons. Dragging a clip
      must not be the only way to move it.
- [ ] Timeline is traversable clip-by-clip in time order, each clip
      announcing type, position/duration and selected state; the
      playhead position is readable and movable without sight.
- [ ] Live regions announce async results (import finished, export
      complete/failed, save) without stealing focus; progress updates
      are throttled so they do not flood the reader.
- [ ] Language of each string is tagged correctly so the reader uses
      Punjabi/Hindi pronunciation for Gurmukhi/Devanagari text, including
      mixed-language project names.

### Per-screen traversal order (acceptance script)

1. **Home:** heading → search projects → new project → templates →
   recent projects list (each: name, duration/date, open action,
   overflow menu: rename/duplicate/delete) → settings. Empty state
   (`noProjectsYet` + `createFirstProject`) is read as text, not skipped.
2. **Editor:** back → project title (rename) → preview (play/pause,
   current time / duration) → timeline (clips in order, add-media) →
   tool rail (text, audio, effects, beauty, captions, … in catalog
   order) → undo/redo → export. Opening a tool panel moves focus to its
   heading; closing returns focus to the tool button.
3. **Tool panels** (text/audio/effects/beauty/captions): heading →
   options in visual order → sliders with values → done/cancel.
   Before/after beauty compare is a toggle with announced state, not
   press-and-hold only.
4. **Export:** heading → resolution → frame rate → quality → export
   button → progress (announced, cancellable) → complete + share.
5. **Settings:** language (options announced in their own script:
   English / ਪੰਜਾਬੀ / हिन्दी) → accessibility → large text → reduce
   motion → help.

### Verification (NOT RUN yet)

- [ ] Full traversal recorded on TalkBack + VoiceOver for the five
      screens above, in all three locales.
- [ ] Desktop keyboard-only pass (Windows/Mac/Linux): visible focus,
      logical tab order, shortcuts do not conflict with reader keys.
- [ ] No control is reachable by touch but missing from traversal, and
      vice versa.

## 3. Large text and text scaling

- [x] (code, widget-tested at 200% on home/editor/settings) UI honours OS text scaling (Android font scale, iOS Dynamic Type,
      desktop scaling) up to at least 200% without loss of content or
      function; no fixed-height text containers that clip.
- [ ] Layouts reflow at large sizes: tool rails scroll or wrap, dialogs
      scroll, timeline labels abbreviate gracefully rather than
      overlapping; primary actions (export, done, cancel) stay reachable.
- [ ] Gurmukhi and Devanagari get adequate line height for matras/
      headline strokes (test the tallest glyphs, e.g. ਪੰਜਾਬੀ, हिन्दी,
      stacked conjuncts) — no clipped ascenders/descenders at any scale.
- [ ] Bundled fonts cover Gurmukhi + Devanagari + Latin with matching
      weights; missing-glyph (tofu) check for every catalog string in
      all three locales. Font bundling is UI-layer work, not in the
      pure-Dart package.
- [ ] Text is real text (not baked into images/icons), selectable where
      appropriate, and captions/subtitles have user size/contrast
      options independent of UI text size.

## 4. Touch targets and input

- [x] (code) Minimum target **48 × 48 dp** (Android) / **44 × 44 pt** (iOS) for
      every tappable control, even when the visible icon is smaller;
      adjacent targets separated so expanded hit areas do not overlap
      ambiguously. (WCAG 2.2 AA floor is 24 × 24 CSS px; TongCut adopts
      the stricter platform sizes.)
- [ ] Timeline clip trim handles, split points and keyframe markers get
      enlarged invisible hit areas plus the stepper/menu equivalents in
      §2 — precision dragging is never required.
- [ ] No action requires multi-finger gestures, long-press, or precise
      timing without an alternative; long-press menus are also reachable
      from a visible overflow button.
- [ ] Reduce-motion setting (`reduceMotion`) disables non-essential
      animation (panel transitions, preview effects previews) and
      autoplay; flashing content stays within WCAG flash thresholds.
- [ ] Haptics/sound are never the only feedback for an action.

## 5. Localisation accessibility notes

- [ ] Language picker lists each language in its own script
      (`TongLocale.nativeName`); switching language re-renders all
      labels, including screen-reader labels, without restart where the
      platform allows.
- [x] No English fallback: the shipped catalog is completeness- and
      coverage-tested (82/82 keyed + 1,920/1,920 UI templates in each
      locale; source scan for hard-coded literals), a missing entry
      shows an honest marker, so a mixed-language screen is a bug.
- [ ] `pa-Arab` (Shahmukhi) and `hi-Latn` requests do not silently
      receive Gurmukhi/Devanagari; they fall back per
      `TongLocale.tryParse` until those scripts are actually supported.
- [ ] Numbers, dates and durations in Punjabi/Hindi UI follow locale
      conventions in the UI layer (not yet implemented in the catalog
      package); placeholder values (`{count}`, `{percent}`) must be
      formatted before substitution.
- [ ] Translations receive a native-speaker review before release
      (**NOT RUN**); current wording is a competent first pass, with
      standard editor loanwords (ਟਾਈਮਲਾਈਨ, ਐਕਸਪੋਰਟ, टाइमलाइन,
      एक्सपोर्ट) kept in local script.

## 6. Acceptance gate for S17 UI work

S17 accessibility is done only when: the §1 contrast rules hold in the
shipped theme (spot-checked against the table), the §2 traversal script
passes on TalkBack and VoiceOver in English, Punjabi and Hindi, large
text at 200% keeps every screen usable, touch targets meet §4, and the
results (device, OS, reader, locale, pass/fail per screen) are recorded.
Until then the status is **planned, not verified**.
