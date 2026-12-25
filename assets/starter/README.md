# TongCut starter asset pack

64 own/generated assets: 8 templates, 12 transitions, 12 filter
presets, 24 stickers, 4 music loops, 4 LUTs.

Every asset is generated programmatically in-house by
`generate_assets.py` (geometric SVG stickers, synthesised WAV music
loops, numeric filter/transition/template definitions, computed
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
