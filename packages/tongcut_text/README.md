# tongcut_text (TongCut S9)

Pure-Dart text layer for TongCut. Zero dependencies, offline-buildable.
Local only in S9 — not pushed to GitHub.

## What's here

- **Text layer model** (`TextLayer`): content in any script (incl.
  Gurmukhi/Punjabi), font family reference (`FontRef`: family, weight,
  italic, file path, fallbacks, bundled/system/user-file source), size,
  colour, stroke / shadow / glow / background box, alignment,
  normalised anchor position, opacity, rotation, line/letter spacing,
  and in/out animation parameters (fade, slides, pop, typewriter;
  easing; slide distance). Eager validation, equality, `copyWith`,
  JSON round-trip.
- **Caption track model** (`CaptionTrack` / `CaptionCue` /
  `CaptionStyle`): language tag (e.g. `pa-Guru`), cues sorted by start,
  speaker + SRT settings preserved, quality `validate()` (overlap,
  long line, reading speed, short cue, many lines — reported, never
  silently fixed), JSON round-trip.
- **SRT** parse + serialize with byte-for-byte round-trip on canonical
  input (multi-line cues, Gurmukhi, positioning settings). Tolerates
  BOM, CRLF, missing/non-sequential indexes (renumbered), `.` millis,
  1–3 millisecond digits. Malformed input throws `SrtParseException`
  with the 1-based line number — bad timing, minutes/seconds ≥ 60,
  end ≤ start, empty cue text, missing blank line between cues.
- **WebVTT export**: header, cue ids, `<v Speaker>`, align/line
  settings from the track style, optional `::cue` STYLE block, text
  escaping by default (`preserveMarkup` opt-in for trusted `<i>` etc.).
  Export only; no WebVTT parser in S9.
- **Own caption style presets** (`captionStylePresets`, 7): Tong
  Classic, Matte Lemon Pop, Bold Outline, Clean Box, Minimal Lower
  Third, Gurmukhi Readable, Top Banner. Original TongCut designs.
- **Sticker layer model** (`StickerLayer`): image / animated image /
  emoji, asset reference, position/scale/rotation/flip/opacity,
  in/out animation, JSON round-trip. Model only — no decoding or
  compositing.
- **FFmpeg filter builder**: `buildDrawtextFilter` and
  `buildSubtitlesFilter` return a filter string (one argv element, not
  shell-quoted; `quoteForShell` provided) plus honest warnings for
  anything drawtext cannot represent (glow, rotation, letter spacing,
  rounded corners, shadow blur, pop/typewriter, multi-line alignment,
  fontconfig family lookup, bold/italic without a font file).
  Escaping: `\ ' : , ; [ ] =` backslash-escaped; `%` → `%%` in
  drawtext text (expansion syntax); Gurmukhi passes through as UTF-8.
  Fade/slide animations become `alpha=` / `x=` / `y=` expressions;
  visibility is `enable=gte(t,start)*lt(t,end)` (end exclusive).
  `textfile=` mode is available and recommended for arbitrary user
  text. Caption burn-in uses `subtitles=...:force_style='...'` with
  ASS colours/alignment/margins.

## Punjabi font — licensing flag

Bundle **Noto Sans Gurmukhi** (Google Noto, **SIL Open Font License
1.1**) for Gurmukhi/Punjabi text and ship the OFL licence text with the
app. `recommendedGurmukhiFont` / `gurmukhiFontLicensingNote` encode
this in code. **NOT RUN in S9:** no font asset is bundled here and the
licence was not re-verified in this package — verify the exact font
release and licence file at bundle time. Never bundle a macOS/Windows
system Punjabi font; those are not licensed for redistribution.

## NOT RUN (honest scope)

- Actual font rendering / GPU text preview or export.
- Executing FFmpeg with the built filter strings (unit-tested only).
- Punjabi font asset bundling / licence verification (see above).
- WebVTT parsing; sticker decoding/compositing; any sticker library.

## Verify

```sh
dart pub get --offline
dart analyze
dart run test/run_tests.dart   # plain runner, exact tally, exit code
```
