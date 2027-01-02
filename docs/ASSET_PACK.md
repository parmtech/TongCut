# Own asset pack — expansion to 148 (pack 1.1.0)

Base: main `0f1279b7` (K4 starter pack, 64 assets). This slice
expands TongCut's own/generated pack and wires the new assets into
the app UI. Own generated assets only; no CapCut or third-party
code, templates, stickers, fonts, music or artwork. AI untouched.

## What was added (+84, 64 → 148)

All generated deterministically by
`assets/starter/generate_assets.py` (geometric/numeric/word
definitions in that script); the original 64 K4 asset files are
byte-unchanged, and their licence records keep the K4
`addedBy`/date. Expansion assets carry their own licence record
(`addedBy: TongCut asset-pack expansion`, `date: 2026-12-27`,
creator TongCut (Parmtech), created in-house, MIT, redistribution
in app + use in user exports allowed, attribution none, commercial
use allowed, perpetual) in `assets/starter/manifest.json` with
SHA-256 + size per asset. Pack version `1.1.0`; asset files total
829,697 bytes (manifest excluded).

| Kind | K4 | Now | Expansion |
|---|---:|---:|---|
| Templates | 8 | 20 | Punjabi Wedding Reel, Anand Karaj Film, Haldi & Mehndi, Sangeet Night, Punjabi Birthday, Bhangra Reel, Punjabi Vlog, Business Promo, Shop Offer, Restaurant Reel, Property Tour, Fitness Reel (categories wedding/punjabi/business/reel; each names its filter, slot transitions and text style) |
| Filters | 12 | 24 | Punjabi Wedding Glow, Haldi Yellow, Mehndi Green, Sangeet Pop, Bridal Soft, Punjabi Festive, Business Clean, Shop Bright, Food Warm, Property Bright, Fitness Punch, Night Reel (own numeric grades) |
| Transitions | 12 | 24 | Dip to Black/White, Wipe Up/Down, Slide Left/Right, Zoom In, Blur Dissolve, Smooth Right, Diagonal Sweep TR, Circle Crop, Squeeze Wide (own timing/easing over generic FFmpeg `xfade` primitives) |
| Stickers | 24 | 60 | 12 geometric SVG shapes (crown, flower, gem, shield, ribbon, price-tag, pin, music-note, camera, gift, balloon, rainbow) + 24 word stickers (8 Punjabi, 4 Hindi, 12 English wedding/reel/business) |
| Text styles | 0 | 12 | Punjabi Title, Wedding Names, Haldi Pop, Sangeet Pop, Reel Hook, Business Clean, Shop Offer, Lower Third Name, Birthday Pop, Vlog Title, Subtitle Clean, Hindi Title |
| Music loops | 4 | 4 | unchanged (canonical pack only, not bundled) |
| LUTs | 4 | 4 | unchanged |

Word-sticker and text-style sample glyphs were verified against
the bundled OFL font cmaps before landing (Noto Sans Gurmukhi /
Devanagari / Latin, Bebas Neue; the named font file is recorded
per word sticker as `glyphVerifiedIn`). No emoji: the bundled
fonts carry none, so none is offered.

## Wired in the app

Bundled byte-identical copies (144 of 148; music stays
canonical-only) under `apps/tongcut/assets/starter/` including
the licence manifest; `test/asset_pack_test.dart` drift-checks
every bundled copy against the canonical pack and rejects
unrecorded bundled files.

- **Templates**: screen lists all 20 with category filter chips
  (all/wedding/punjabi/business/reel/starter); using one creates
  the real saved draft as before, now recording the template's
  text-style id on its text clips.
- **Filters**: Filters sheet gains "Own asset pack filters" (all
  24). A pack filter applies through the shared colour grade
  (`gradeForPackFilter`: saturation/gamma/RGB shifts mapped to
  grade sliders, hue approximated by temperature/tint — labelled
  in the sheet) in preview and export, recording `packFilterId`
  on the clip; a manual grade edit clears that id. Photo editor
  already listed pack filters and now shows all 24.
- **Transitions**: Edit sheet gains "Own asset pack transitions"
  (all 24). Export uses the preset's exact FFmpeg `xfade`
  primitive via the new allowlisted
  `TransitionInstance.xfadeOverride` in `tongcut_motion`;
  preview renders the measured shaped alpha/sampling model
  (slice H; labelled approximations remain — not pixel-identical).
- **Word stickers**: Stickers sheet gains the 24 pack word
  stickers, drawn in their bundled font and burned into export
  via the existing media-less sticker `drawtext` path.
- **Text styles**: Text sheet gains the 12 pack styles; applying
  one sets font/bold/box/size/position/colour and records
  `textStyleId` on the added/edited text clip.
- **Shape stickers**: all 36 SVG shapes are bundled and listed in
  the photo editor; the artwork is still not rendered there or in
  the editor (recorded in the session only, labelled as before).
  Superseded by the SVG shape-sticker rendering slice below.

## Proven (executed, exact)

- Generator: `generated 148 assets {filter 24, lut 4, music 4,
  sticker 60, template 20, textStyle 12, transition 24}
  totalBytes=829697`; `--check` PASS (148 assets byte-identical
  to regeneration, no unrecorded files).
- Original 64 K4 asset files byte-unchanged against base main
  (only `generate_assets.py` + `manifest.json` changed in the
  canonical pack).
- Glyph verification: every codepoint of all 24 word stickers
  and 12 text-style samples exists in its named bundled font
  file (checked against the TTF cmaps on the build host; one
  sample bullet that failed was replaced before landing).
- Package/app test tallies: recorded in the PR from CI on the
  exact head (this doc does not quote a run for another commit).

## NOT RUN / not claimed

- Real-device rendering/export of the new presets, templates,
  word stickers and text styles — NOT RUN (host/CI evidence only).
- Shaped-transition preview parity (circle/squeeze/diagonal):
  preview renders the measured alpha/sampling model (slice H);
  export shape is exact `xfade`.
  Pixel parity NOT RUN.
- Pack-filter grade mapping is a documented approximation of the
  pack's exact FFmpeg chain (hue via temperature/tint); measured
  preview/export parity for pack filters NOT RUN.
- SVG shape-sticker rendering on a real device — NOT RUN
  (host/CI evidence only; see rendering slice below).
- Music-loop browser/apply UI and bundling — not in this slice
  (superseded by the music/templates slice below).
- Save-own-template/share, user packs, store/signed builds — NOT RUN
  (save-own-template/share-file superseded below; user packs and
  store/signed builds still NOT RUN).

## SVG shape-sticker rendering slice (after pack 1.1.0)

Base: main `b3d7d25a` (pack 148 merged, PR #112). The 36 own SVG
shapes now render everywhere they are offered, from one in-app
parser/painter (`apps/tongcut/lib/editor/svg_sticker.dart`, no
third-party SVG library/assets; external references and unknown
elements fail closed): Stickers-sheet thumbnails, editor preview
overlay at export geometry, photo preview at recorded bounds.
Video export rasterises the shape in-app to a transparent PNG and
composites it with FFmpeg `overlay` at the same
position/size/timing (`stickerShapeId`/`stickerSizeFraction` clip
properties; a missing rasterisation warns, never silently drops;
a load/parse failure refuses the export). Photo PNG export draws
the artwork at the recorded bounds and refuses an unknown sticker
id instead of exporting without it. Word stickers unchanged
(drawtext). AI untouched.

Proven locally (exact): `flutter analyze` clean; new
`test/svg_sticker_test.dart` 6/6 (all 36 shapes parse + rasterise
with opaque-pixel and transparent-corner proof, heart centre
colour #FFC53D, fail-closed parser, widget paint, planner overlay
geometry + preview-layer parity + missing-PNG warning, real
FFmpeg synthetic export frame pixel proof, photo export pixel
proof + unknown-id refusal). Full app suite tally recorded in the
PR from CI on the exact head. Design screenshots from actual code
(templates wedding phone+desktop, stickers sheet with shapes,
filters pack section) captured headlessly — not device
screenshots. Real-device shape-sticker rendering/export NOT RUN.

## Music browser/bundling + save-own-template (after SVG stickers)

Base: main `cbe3794f`. The 4 own generated music loops are now
bundled byte-identical in the app (all 148 pack assets bundled,
drift-checked), with an Audio-sheet Own music library (manifest
licence-validated catalogue, preview play/stop, SHA-256 + WAV
verified install, add as music-role clip at the playhead).
Save-own-template landed with sanitised snapshots (user media →
placeholder slots, no device paths, bundled music kept as a bundle
reference), Your-templates list/use/export-file/import/delete.
Detail + NOT RUN list: docs/MUSIC_TEMPLATES.md.

## Roadmap backlog — 10,000+ worldwide templates (owner note 2026-12-27)

Owner direction: templates are not Punjabi-only long term — the
catalogue must grow to **10,000+ templates worldwide**, later on.
Current focus is unchanged (canvas/timeline/parity/device gates);
this is a recorded backlog item, not current scope, and no
10k catalogue exists or is claimed today (20 bundled templates).

Architecture requirements when expansion starts:
- Template system must scale to 10k+ entries: indexed catalogue
  (id/category/language/region/occasion/canvas/tags), fast
  search + filters, virtualised grid (no loading all assets).
- Categories worldwide: cultures/languages/regions, occasions
  (wedding, birthday, business, travel, sports, festivals…),
  formats (reel/short/long/photo), styles — Punjabi set is the
  first pack, not the ceiling.
- Packs + download-on-demand: small bundled starter pack stays
  offline; larger packs downloadable per category/language,
  cached, removable, size shown before download; core editing
  never requires a download or account.
- Every template still own/generated or licence-recorded in the
  manifest before it lands; no third-party/CapCut templates.
- Catalogue updates must not break saved drafts/user templates
  (stable ids, versioned pack format, migrations).

## Animated stickers (pack 1.3.0, slice 12)

+14 own animated stickers (`stickers/anim-<id>.json`,
`tongcut-animated-sticker` v1 declarative keyframed vector
documents generated in `generate_assets.py`, per-asset MIT licence
records, generator `--check` PASS 186, bundled byte-identical and
drift-tested). Live sheet previews, playhead preview and
per-export-frame raster overlay share one frame-at-time evaluation;
missing/corrupt assets refuse export. Detail:
docs/ANIMATED_STICKERS.md. Real-device rendering/export NOT RUN.

## Library content depth + downloadable packs (pack 1.4.0, slice 16)

Pack 1.3.0 (186 assets) -> 1.4.0 (326 assets, 5,479,969 asset
bytes): every category materially larger, all own/generated by
`generate_assets.py` with per-asset MIT licence records
(`addedBy: TongCut slice 16 (library content depth)`), bundled
byte-identical into the app and drift-tested; the previous 186
asset files, metadata and licence records are byte-unchanged.
Generator `--check` PASS 326.

| Kind | Before | Now | Added |
|---|---:|---:|---|
| Music loops | 4 | 16 | 12 own loops, varied tempo (64-132 BPM) and mood (calm/focus/energetic/celebration/night/nature), beat metadata (`beatsPerBar`, `beatIntervalSeconds`, `firstBeatOffsetSeconds`) in the manifest; Audio sheet shows mood |
| Sound effects | 24 | 48 | 24 own synthesised effects (same DSP families, own pitch/duration per effect) |
| Filters | 24 | 48 | 24 own numeric grades (travel/nature/food/portrait/sport/city/vintage/mono/celebration/education/music) |
| Transitions | 24 | 40 | 16 own timing/easing presets over further generic FFmpeg `xfade` primitives (rectcrop, distance, smoothup/down, vert/horz open/close, diagbl/br, hl/hr/vu/vd slice, fadegrays, squeezev; allowlisted in tongcut_assets + tongcut_motion; preview blends generically and is labelled, export shape is exact) |
| Stickers | 74 | 98 | 12 geometric SVG shapes (48 total) + 12 word stickers (36 total, glyph-verified in the bundled OFL fonts); 14 animated unchanged |
| Text styles | 12 | 24 | 12 own styles across travel/sport/food/education/music/nature/family/fashion/technology/celebration/Punjabi/Hindi |
| LUTs | 4 | 12 | 8 own computed `.cube` LUTs, listed in the Colour sheet |
| Templates | 20 | 40 | 20 own templates across worldwide categories (travel/sport/food/education/music/nature/family/fashion/technology/celebration/portrait) — still a starter set, far from the owner-later 10,000+ template backlog, which this slice does not claim |

Every new item works through the existing preview=export paths
(manifest-driven music/SFX browsers, pack filter grade, pack
transition `xfadeOverride`, template instantiation, word/text
drawtext, SVG shape raster overlay, LUT install + `lut3d`), not
catalogue-only entries.

### Downloadable packs: import a local pack file

There is no TongCut store, server, account or network download,
and none is invented here. A downloadable pack is one
user-picked local file, `*.tongcut-pack.json`
(`tongcut-asset-pack` v1): a manifest (pack id, name, version,
assets with SHA-256 + size + metadata + complete licence record)
with each asset's bytes base64-embedded. Settings -> Library
packs imports by file path or the system file picker
(Android/iOS), lists installed packs with asset count/version/
size, and uninstalls with confirmation. New Settings strings are
in the EN/PA/HI catalog (native-speaker review still NOT RUN).

Validation is fail-closed and names the refusal: unknown
format/version/kind/key, path traversal, duplicate ids/files,
declared/decoded size or SHA-256 mismatch, oversize pack
(64 MiB file/total, 16 MiB per asset, 500 assets), incomplete
licence record, script/code/external-reference keys, unbundled
font ids, and content that does not parse through the same model
preview/export use (filter/transition/template/text-style/word
parsers, SVG + animated-sticker parsers, `.cube` parser, WAV
verifier; template references must resolve against bundled +
same-pack ids). Asset ids/files follow the starter-pack layout,
so an asset colliding with the bundled pack or another installed
pack is refused instead of shadowing it. Version rules: identical
re-import is a no-op, same version with different content is a
refused conflict, a downgrade is refused, a newer version upgrades
atomically (staging directory + rename swap). Installed packs
persist in `library-packs/` beside the drafts directory and merge
into every catalogue (templates, filters, transitions, word/
shape/animated stickers, text styles, music, SFX, LUTs); a
corrupt installed pack fails catalogue loads closed by name and
shows its error in Settings so it can be uninstalled. Declarative
assets only — a pack cannot carry code, fonts or external
references. Uninstalling removes the catalogue entries; projects
already made are not deleted, and an export that still needs a
removed asset refuses by name instead of silently dropping it.

NOT RUN / not claimed: real-device rendering/export of the new
content and of imported packs, native-speaker review of the new
strings, and any store/server download (none exists). The
10,000+ worldwide template catalogue remains the owner-later
backlog.

## Library depth 2 + catalogue scale architecture (pack 1.5.0, slice D)

Pack 1.4.0 (326 assets) -> 1.5.0 (480 assets, 9,666,715 asset
bytes): 154 further own/generated assets from
`generate_assets.py` with per-asset MIT licence records
(`addedBy: TongCut slice D (library depth 2)`), bundled
byte-identical into the app and drift-tested; the previous 326
asset files, metadata and licence records are byte-unchanged
(verified by SHA-256 + licence comparison against the 1.4.0
manifest). Generator `--check` PASS 480. Word-sticker/text-style
glyphs verified against the bundled OFL font cmaps.

| Kind | Before | Now |
|---|---:|---:|
| Templates | 40 | 64 (new kids/pets/automotive/home/health/news + more wedding/Punjabi/travel/food/sport/music/family/education; depth templates carry search tags) |
| Transitions | 40 | 56 |
| Filters | 48 | 72 |
| Stickers | 98 | 128 (60 geometric SVG shapes, 48 word, 20 animated) |
| Text styles | 24 | 36 |
| Music loops | 16 | 32 |
| Sound effects | 48 | 72 |
| LUTs | 12 | 20 |

Catalogue scale architecture for the owner-later 10,000+
template catalogue (not claimed as content): `LibraryIndex` in
`tongcut_assets` is an inverted-token index over
id/name/category/tags/canvas/kind with exact-before-prefix
ranking, AND semantics, kind/category/tag filters, facet counts
and stable pagination; duplicate ids fail closed. It is proven
on the bundled 480-entry pack and on a synthetic 10,000-entry
catalogue (exact facet/tag-page assertions; host timings only,
not device performance). Catalogue loaders are manifest-driven
(starter id lists are display-order prefixes), so pack growth
needs no code-list edits. The Templates screen searches through
the index with category facet chips + counts, a live-region
result count and a virtualised sliver grid. Local pack import
now accepts up to 10,000 assets per pack (was 500) under the
unchanged 64 MiB pack / 16 MiB per-asset byte caps and the same
fail-closed hash/licence/content validation; a synthetic
1,500-asset pack import + index search + uninstall is tested,
and 10,001 assets are refused by name. There is still no
hosted store, server, account or network download, and no
10,000-template catalogue is bundled or claimed.

NOT RUN / not claimed: real-device rendering/export/search
performance of the new content and imported packs,
native-speaker review of new strings, shaped-transition
preview renders the measured model, labelled (export shape exact via
xfade), and any store/server download (none exists).

## Library depth 3 (pack 1.6.0, slice G)

Pack 1.5.0 (480 assets) -> 1.6.0 (528 assets, 12,500,521
asset bytes): 48 further own/generated assets from
`generate_assets.py` with per-asset MIT licence records
(`addedBy: TongCut slice G (library depth 3)`), bundled
byte-identical into the app and drift-tested; the previous
480 asset files and licence records are unchanged.
Generator `--check` PASS 528.

| Kind | Before | Now |
|---|---:|---:|
| Templates | 64 | 72 (city vlog, morning run, cafe, monsoon, harvest festival, wedding soft, kids candy, news morning; search tags) |
| Transitions | 56 | 72 (gentle/snap fades, wipe/slide/smooth variants, shape variants, dip-black quick, blur quick; own timing/easing over generic xfade primitives) |
| Filters | 72 | 80 (city night, monsoon green, cafe warm, gym contrast, wedding soft, kids candy, news crisp, harvest gold) |
| Music loops | 32 | 48 (mood/beat metadata + search tags on every new loop) |
| Stickers / text styles / SFX / LUTs | 128 / 36 / 72 / 20 | unchanged |

NOT RUN / not claimed: real-device rendering/export/search
performance of the new content, native-speaker review of
new asset names (PA/HI first pass in the l10n catalog),
shaped-transition preview renders the measured model, labelled (export
shape exact via xfade), and any store/server download
(none exists). Still below premium library scale; the
10,000+ template catalogue remains owner-later.

## Library scale, parameterised (pack 1.7.0, slice J)

Pack 1.6.0 (528 assets) -> 1.7.0 (1,014 assets, 12,701,362 asset
bytes, +200,841): 486 further own/generated assets from
`generate_assets.py`, expanded combinatorially from small own
parameter definitions instead of hand-listed binaries, each with
its own MIT licence record (`addedBy: TongCut slice J (library
scale, parameterised)`), bundled byte-identical into the app and
drift-tested; the previous 528 asset files and metadata are
byte-unchanged and every asset's resolved licence record is
unchanged (verified against the 1.6.0 manifest).
Generator `--check` PASS 1014. Total growth is about 0.77 MB per
copy before the manifest encoding fix below, versus about
16.9 MB per copy had the 96 new music loops shipped as WAV
binaries like the first 48.

Manifest encoding (size fix, same pack 1.7.0, same assets): with
a complete licence record repeated inline per asset the manifest
reached 1,107,130 bytes per copy, too large to land reliably.
Identical records are now stored once in a top-level
`licenceRecords` table of complete records (8 records for 1,014
assets; the slice-J record alone covers the 486 new assets) and
each asset carries `"licenceRef": <table index>`; an asset's
`kind` is omitted because its `file` directory encodes it exactly
(`filters/` -> filter, `text-styles/` -> textStyle, ...), and
assets are one compact JSON object per line under a readable
header/table. Each manifest copy is now 389,378 bytes (canonical
and bundled byte-identical, drift-tested, size-gated < 400,000
bytes in `asset_pack_test.dart`). The parser
(`packages/tongcut_assets`) resolves ref + kind so every asset
still carries its complete record; the resolved manifest is
field-for-field identical to the inline encoding. The old
inline-`licenceRecord` + explicit-`kind` encoding still parses
(existing pack files keep importing, and pack export still writes
inline so exported packs import into older builds); pack import
also accepts the table encoding. An unknown/out-of-range
`licenceRef`, a record given both inline and by reference, a kind
disagreeing with the file directory, or an unknown manifest key
fails closed by name — no asset ever gets a defaulted licence.

| Kind | Before | Now | Parameterised expansion |
|---|---:|---:|---|
| Transitions | 72 | 190 | +118 pace variants (micro 0.15s / standard 0.45s / long 1.10s, own easing) over all 40 generic FFmpeg `xfade` primitives, skipping combos already in the pack. Variants are timing presets over the same 40 primitives, not new transition effects; preview still blends generically and is labelled, export shape is exact |
| Music loops | 48 | 144 | +96 parameterised definitions (`music/<id>.json`: 12 own chord-progression families x 8 keys, mood + bpm + beat metadata + search tags), synthesised to WAV on install by `MusicLoopPreset` in `tongcut_assets` with the same sine+harmonic recipe as the WAV loops. No WAV binary is bundled for them (each definition < 1 KB vs 176,444 bytes per WAV loop) |
| Filters | 80 | 160 | +80 strength variants (soft/classic/bold/max) of 20 own colour families, numeric params scaled per strength |
| Templates | 72 | 168 | +96 format variants (reel 9:16 / portrait 4:5 / square 1:1 / wide 16:9, own slot pacing) of 24 own themes across wedding/celebration/travel/food/sport/business/kids/pets/music/nature/family/fashion/technology/education/Punjabi/Hindi/automotive/home/health/news; each references a real pack filter, text style and transitions |
| Stickers | 128 | 176 | +48 geometric SVG variants (star/burst/polygon point counts, ring/badge/diamond/arrow/sparkle variants), rendered/exported through the existing SVG path |
| Text styles | 36 | 84 | +48 placement variants (top/bottom/centre/banner) of 12 own bases; sample glyphs reused from the glyph-verified styles in the same bundled OFL fonts |
| SFX / LUTs | 72 / 20 | unchanged | SFX synthesis is not parameterised in this slice; LUTs stay computed `.cube` files |

Every new item works through the existing preview=export paths
(manifest-driven catalogues; parameterised music is verified
against its manifest hash/licence, parsed fail-closed, checked
against its manifest metadata, synthesised, WAV-verified, then
previewed/added exactly like a WAV loop; a definition that
disagrees with its manifest is refused by name). Pack import
accepts parameterised music assets under the same rules.

Catalogue scale proof: `LibraryIndex` gains tag and canvas facets
plus a canvas filter; the package suite proves exact
search/facet/pagination counts on the bundled 1,014-entry pack
(486 `parameterised`-tagged entries) and on synthetic 10,000- and
50,000-entry catalogues (host timings only, printed by the suite;
device search/import performance NOT RUN). Synthetic catalogues
are architecture proof, not bundled content.

Pack transfer: file import is unchanged. URL import is
deliberately not offered — TongCut is offline-first with no
account, server or network, and fetching a pack would break that
rule — so small packs also travel as chunked QR/share-code lines
(`TONGCUT-PACK-QR/1 <sha256> <index>/<total> <base64url>`, 900
chars per line, 256 KiB decoded cap) that the user scans or
pastes in Settings -> Library packs. Reassembly is fail-closed
(same hash/total on every line, complete indices, no conflicting
duplicate, SHA-256 verified) and the reassembled pack then passes
the exact same validation as a file import; an installed pack can
be exported back to a share code. Larger packs keep using the
user-picked `.tongcut-pack.json` file; the over-cap refusal says
so. There is still no hosted store, server, account or network
download, and no 10,000-template catalogue is bundled or claimed:
168 templates is a larger starter set, and the 10,000+ worldwide
template catalogue remains the owner-later backlog (EXCLUDED).

NOT RUN / not claimed: real-device rendering/export/search
performance of the new content, parameterised-loop playback and
share-code scanning on devices (host/CI evidence only; paste
import is widget-tested, camera QR scanning is not built),
native-speaker review of the new Settings strings and of the
485 first-pass PA/HI catalog entries for the new asset names
(combinatorial word-map translations, coverage-tested for
presence/script, not reviewed for quality).
Still below premium library scale in SFX (72), LUTs (20) and
recorded-music variety: the new loops are own synthesised chord
progressions, not recorded tracks.
