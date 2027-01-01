# TongCut starter asset pack

480 own/generated assets (pack 1.5.0): 64 templates, 56
transitions, 72 filter presets, 128 stickers (60 geometric SVG +
48 word stickers + 20 animated stickers), 36 text styles, 32 music
loops, 72 sound effects, 20 LUTs. Earlier packs are
byte-unchanged; expansions are documented in docs/ASSET_PACK.md
(including slice-D library depth 2, +154 assets with search tags,
and the downloadable-pack import format), docs/AUDIO_SFX_BEATS.md
and docs/ANIMATED_STICKERS.md.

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
