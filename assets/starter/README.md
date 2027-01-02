# TongCut starter asset pack

1,014 own/generated assets (pack 1.7.0): 168 templates, 190
transitions, 160 filter presets, 176 stickers (108 geometric SVG +
48 word stickers + 20 animated stickers), 84 text styles, 144 music
loops (48 synthesised WAV + 96 parameterised definitions in
`music/<id>.json`, synthesised to WAV on install), 72 sound
effects, 20 LUTs. Earlier packs are byte-unchanged; expansions are
documented in docs/ASSET_PACK.md (including slice-J parameterised
library scale and the downloadable-pack file + QR/share-code
import formats), docs/AUDIO_SFX_BEATS.md and
docs/ANIMATED_STICKERS.md.

Every asset is generated programmatically in-house by
`generate_assets.py` (geometric SVG stickers, synthesised WAV music
loops and SFX, parameterised music-loop definitions, numeric
filter/transition/template definitions, computed `.cube` LUTs). No third-party asset and no other editor's asset,
template, sticker, music, font or artwork is used or copied.

`manifest.json` is the licence manifest (389,378 bytes; the
bundled copy under `apps/tongcut/assets/starter/` is
byte-identical): per asset it records id, file, SHA-256, size and
metadata, plus a `licenceRef` index into the top-level
`licenceRecords` table of complete licence records (8 shared
records for 1,014 assets; creator TongCut/Parmtech, created
in-house, MIT, redistribution in app + use in user exports
allowed, attribution none, commercial use allowed, perpetual).
An asset's kind is encoded by its file directory (`filters/` ->
filter, `text-styles/` -> textStyle, ...). The parser resolves
ref + kind, and still reads the old inline-`licenceRecord` +
explicit-`kind` encoding; an unknown `licenceRef` fails closed.
See `docs/LICENCES.md` for the policy this satisfies and
`docs/K4_ASSETS_PROXY.md` for the proof record.

Regenerate / verify (deterministic, byte-identical):

```
python3 generate_assets.py           # regenerate beside this file
python3 generate_assets.py --check   # verify hashes + no unrecorded files
```

Do not hand-edit generated files; change the definitions in
`generate_assets.py` and regenerate so the manifest stays truthful.
