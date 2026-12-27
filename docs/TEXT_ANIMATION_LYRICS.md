# Text animation + lyrics highlight

Own in/out/loop text animation presets and lyrics-style
line-by-line highlight from manual captions. No third-party
animation assets; auto captions are AI and skipped — lyrics mode
only restyles captions the user typed or imported (SRT/WebVTT).

## What shipped

- `packages/tongcut_text/lib/src/animation.dart` — one set of
  formulas for both surfaces:
  - `TextAnimationSet` (in / out / loop), JSON round-trip,
    fail-closed parsing. In/out kinds: fade, slide (4 directions),
    scale (legacy `pop` evaluates identically), typewriter
    (grapheme-cluster reveal/erase; Gurmukhi/Devanagari conjuncts
    are never torn apart), bounce (decaying sine hops). Loop kinds:
    pulse, bounce, fade, slide/sway.
  - 8 own named presets (None, Lemon Fade, Rise, Pop Scale,
    Typewriter, Bounce, Gentle Pulse, Lyric Bounce).
  - `evaluateTextAnimation` — preview math at an instant
    (opacity / offset fraction / scale / visible clusters).
    Typewriter is linear and quantized to the same steps export
    emits, so preview and export show the identical prefix.
  - `buildTextAnimFfmpeg` — the same math as drawtext expressions
    (`alpha=`, quoted `x=`/`y=` offsets, `fontsize=` scale) over
    absolute export time; `typewriterSegments` for the stepped
    reveal/erase (max 60 segments, longer texts reveal several
    clusters per step). Slide distance is authored on a 1080px
    reference canvas and scaled by real canvas height both sides.
  - In+out longer than the clip clamp proportionally (shared
    `effectiveAnimDurations`).
  - `LyricsSettings` + `lyricsLinesFor`: single-line cue shows
    previous/current/next caption lines (current highlighted,
    neighbours dimmed); multi-line cue highlights one line at a
    time, cue duration split evenly across its lines (manual
    timing, no audio analysis).
  - Package `buildDrawtextFilter` now represents pop/scale,
    bounce, loop and typewriter (chained stepped segments) instead
    of warning; `TextLayer` carries loop animation in JSON.
    Unanimated filter strings are byte-identical to before.
- App wiring (`apps/tongcut/lib/editor/text_animation.dart`):
  clip properties `textAnimation` / `lyrics` (JSON-safe, round-trip
  the `.tongcut` draft). Unreadable stored data refuses export
  with the clip named; preview falls back to no animation.
- Controller: `addTextClip(animation:)`, `setClipTextAnimation`
  and `applyLyricsSettings` (all caption clips, one command) —
  undoable. Lyrics with no caption clips explains and stores
  nothing.
- Text sheet: preset chips + in/out/loop chip rows + duration
  slider + summary; saved with the clip / applied on add.
  Captions sheet: Lyrics mode switch, highlight colour, neighbour
  dim slider, show-neighbours switch, apply button.
- Preview overlay evaluates the animation at the playhead
  (opacity/translate/scale/typewriter prefix) and renders lyrics
  lines with the highlighted line on the caption anchor.
  Preview layer list carries animation/lyrics detail.
- Export planner composites the same expressions/segments and
  lyrics lines (highlight colour, dimmed neighbours at one line
  gap). Legacy unanimated text/caption output is unchanged.

## Honest limits

- Lyrics + typewriter on the same caption clip: lyrics rendering
  wins; the typewriter reveal is not applied (other animation
  expressions still apply). Text clips are unaffected.
- Preview scale transforms the whole text block (line spacing
  scales with it); export scales drawtext `fontsize` (line gap
  fixed). Single-line text matches; multi-line spacing differs
  slightly mid-animation.
- Lyrics timing is cue/line timing only — no word-level karaoke
  timing and no beat/audio analysis (manual captions; AI skipped).
- Neighbour lines can extend past the frame edge when the caption
  anchor is at the very top/bottom margin; they are not clamped.
- Headless screenshots are renders from actual code, not device
  screenshots. Device behaviour, screen-reader traversal and
  on-device export of animated text: NOT RUN.

## Verification (local, this slice)

- `packages/tongcut_text`: `dart analyze lib` clean;
  `dart run test/run_tests.dart` 44/44 tests, 347 assertions
  (was 35/231; +9 animation/lyrics tests).
- App: `flutter analyze --no-fatal-infos` clean;
  `test/text_animation_test.dart` 10/10 incl. real-FFmpeg
  synthetic export (distro FFmpeg 9.1, libx264) with ffprobe +
  pixel proof: typewriter reveal grows white-pixel count,
  fade-in brightens, scale-in grows, lyrics Matte Lemon highlight
  + dimmed neighbours present in frame. The pinned LGPL build
  path is exercised by CI, not this local run.
- Screenshots from code (headless, synthetic project):
  `tongcut-editor-lyrics-phone-from-code.png`,
  `tongcut-text-animation-phone-from-code.png`,
  `tongcut-captions-lyrics-phone-from-code.png` in
  `~/workspace/your_files/tongcut-design-from-code/`.
