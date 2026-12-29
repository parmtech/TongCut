# tongcut_assets

TongCut's own starter asset pack model + proxy-media editing logic
(worker K4). Zero dependencies, pure Dart.

## Starter pack (`assets/starter/`)

186 own/generated assets (pack 1.3.0) — 20 templates, 24
transitions, 24 filter presets, 74 stickers (36 programmatic SVG
+ 24 glyph-verified word stickers + 14 animated stickers), 12
text styles, 4 music
loops (synthesised WAV), 24 sound effects (synthesised WAV,
audio slice 3), 4 LUTs (`.cube`) — all generated
deterministically by
`assets/starter/generate_assets.py` from geometric/numeric
definitions in that script. No third-party or other-editor asset,
template, sticker, music or artwork is used.

`assets/starter/manifest.json` is the licence manifest: every asset
has a complete record (creator, in-house source, MIT, redistribution
+ export use allowed, no attribution, perpetual) plus SHA-256 and
size. `AssetPackManifest.validate()` enforces completeness;
`python3 assets/starter/generate_assets.py --check` proves the
on-disk files are byte-identical to a fresh regeneration and that no
unrecorded file hides in the pack.

Filter chains use only LGPL FFmpeg filters (`colorbalance`, `hue`,
`curves`); transitions are own timing/easing over generic `xfade`
primitives; templates are user-filled slot layouts (no sample media
bundled).

## Proxy editing

`ProxyPolicy` per device class (low-end: 720 long side / 30 fps;
mid: 960 / 30; high-end/desktop: 1280 / 60), `proxyFfmpegArgs`
(GPL encoders refused), `ProxyRecord` staleness/drift validation,
and `SourceSelector`: preview uses a ready proxy, **export always
uses the original full-resolution source** — enforced, with a guard
that refuses exporting from a proxy file.

## Tests + synthetic 4K proof

```
dart pub get
dart analyze
dart test/run_tests.dart        # exact tally, verifies real pack files
python3 ../../assets/starter/generate_assets.py --check
dart tool/proxy_perf.dart --seconds=1 --fps=24
```

`tool/proxy_perf.dart` generates synthetic 3840x2160 media with
FFmpeg lavfi, generates the proxy with the package's own args,
extracts a preview frame from the proxy, exports full-res from the
original with a starter grade, probes everything with ffprobe, and
prints measured times/sizes. Host measurements only — no device
performance is claimed. See `docs/K4_ASSETS_PROXY.md`.
