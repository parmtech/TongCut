# TongCut starter asset pack

186 own/generated assets (pack 1.3.0): 20 templates, 24
transitions, 24 filter presets, 74 stickers (36 geometric SVG +
24 word stickers + 14 animated stickers), 12 text styles, 4 music
loops, 24 sound effects, 4 LUTs. The original K4 64 are
byte-unchanged; the +84 expansion (wedding / Punjabi / business /
reel) is documented in docs/ASSET_PACK.md, the +24 SFX in
docs/AUDIO_SFX_BEATS.md, the +14 animated stickers in
docs/ANIMATED_STICKERS.md.

Every asset is generated programmatically in-house by
`generate_assets.py` (geometric SVG stickers, synthesised WAV music
loops and SFX, numeric filter/transition/template definitions, computed
`.cube` LUTs). No third-party asset and no other editor's asset,
template, sticker, music, font or artwork is used or copied.

`manifest.json` is the licence manifest: per asset it records id,
kind, file, SHA-256, size, metadata, and a complete licence record
(creator TongCut/Parmtech, created in-house, MIT, redistribution in
app + use in user exports allowed, attribution none, commercial use
allowed, perpetual). See `docs/LICENCES.md` for the policy this
satisfies and `docs/K4_ASSETS_PROXY.md` for the proof record.

Regenerate / verify (deterministic, byte-identical):

```
python3 generate_assets.py           # regenerate beside this file
python3 generate_assets.py --check   # verify hashes + no unrecorded files
```

Do not hand-edit generated files; change the definitions in
`generate_assets.py` and regenerate so the manifest stays truthful.
