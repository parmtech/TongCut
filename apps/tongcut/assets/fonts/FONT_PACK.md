# TongCut bundled font pack (K2)

Own asset pack for text/caption burn-in. Every font is SIL Open Font
License 1.1 (OFL); the full licence text for each family ships in
`licenses/` beside the fonts and inside the app. No CapCut font,
asset or trademark is included. Fonts are bundled (not downloaded)
so text export works offline and renders identically on every
device: FFmpeg `drawtext` gets `fontfile=` pointing at the installed
copy, `subtitles` (libass) gets `fontsdir=` — the Android FFmpeg
build has no fontconfig, by design.

| File | Family | Weight | Script | Licence | SHA-256 |
|---|---|---|---|---|---|
| NotoSans-Regular.ttf | Noto Sans | 400 | Latin/Greek/Cyrillic | OFL-1.1 | 89c3c497f618fdaa0b2d1e98fef93582f28c71debd2c4a8cdf41f190ced2909d |
| NotoSans-Bold.ttf | Noto Sans | 700 | Latin/Greek/Cyrillic | OFL-1.1 | e83493c945848ecd4a9ad0f6d19164541a0d3e23a9c952304a00a46e00272ac5 |
| NotoSansGurmukhi-Regular.ttf | Noto Sans Gurmukhi | 400 | Gurmukhi (Punjabi) | OFL-1.1 | 1db960ff6f506a98f5b3ece78f54618388c6187e7edf8ceee5ab63389c0db3ab |
| NotoSansGurmukhi-Bold.ttf | Noto Sans Gurmukhi | 700 | Gurmukhi (Punjabi) | OFL-1.1 | ded9c1f56a7ed0b835cfef5dd642f26cfc0f41a16fbc08008d376ddcc91d606e |
| NotoSansDevanagari-Regular.ttf | Noto Sans Devanagari | 400 | Devanagari (Hindi) | OFL-1.1 | 79a470365ccb210fa3c7d8d8ff2e005ef9d983cfd067f735a0caf7e15070ca9f |
| NotoSansDevanagari-Bold.ttf | Noto Sans Devanagari | 700 | Devanagari (Hindi) | OFL-1.1 | 77ad688cfe1dc55185bf4edb4db3c614202c65dd23a1463ad0e23fc52bcc9a5c |
| BebasNeue-Regular.ttf | Bebas Neue | 400 | Latin display/titles | OFL-1.1 | 08e4623805102d819f58601e46e345648846075e363b2ceb23313c2d1c83ec73 |

Provenance: Noto static TTFs from the Noto Project (OFL, see
`licenses/Noto*-OFL.txt`); Bebas Neue from Dharma Type via the
google/fonts repository (OFL, see `licenses/BebasNeue-OFL.txt`).
Reserved Font Names apply per OFL: modified versions must be
renamed. Total pack size ≈ 1.6 MB.

Catalogue + script detection + install-to-files-dir logic:
`apps/tongcut/lib/editor/font_pack.dart`. Export wiring:
`export_planner.dart` picks the font by clip `fontId` property or
by detected script (Gurmukhi/Devanagari/Latin) and `fontBold`.
