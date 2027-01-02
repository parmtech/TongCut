# tongcut_assets

TongCut's own starter asset pack model + proxy-media editing logic
(worker K4). Zero dependencies, pure Dart.

## Starter pack (`assets/starter/`)

1,014 own/generated assets (pack 1.7.0) — 168 templates, 190
transitions, 160 filter presets, 176 stickers (108 geometric SVG
+ 48 glyph-verified word stickers + 20 animated stickers), 84
text styles, 144 music loops (48 synthesised WAV + 96
parameterised definitions synthesised to WAV on install, mood +
beat metadata), 72 sound effects (synthesised WAV), 20 LUTs
(`.cube`) — all generated deterministically by
`assets/starter/generate_assets.py` from geometric/numeric
definitions in that script. No third-party or other-editor asset,
template, sticker, music or artwork is used.

`assets/starter/manifest.json` is the licence manifest
(389,378 bytes): identical complete licence records are stored
once in a top-level `licenceRecords` table (8 records for 1,014
assets; creator, in-house source, MIT, redistribution + export
use allowed, no attribution, perpetual) and each asset references
one by `licenceRef` index, with its kind encoded by its file
directory, plus SHA-256 and size per asset. The parser resolves
ref + kind and still reads the old inline-`licenceRecord` +
explicit-`kind` encoding (existing pack files); an unknown
`licenceRef` fails closed. `AssetPackManifest.validate()`
enforces completeness (including table entries complete, unique
and referenced); `python3 assets/starter/generate_assets.py
--check` proves the on-disk files are byte-identical to a fresh
regeneration and that no unrecorded file hides in the pack.

`LibraryIndex` (src/library_index.dart) is the catalogue-scale
search architecture: inverted token index over id/name/category/
tags/canvas, kind/category facets and paged results, proven in
tests on a synthetic 10,000-entry catalogue (no 10k catalogue is
bundled or claimed).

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
