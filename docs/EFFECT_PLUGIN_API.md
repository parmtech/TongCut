# TongCut effect plugin API (v1.0)

Declarative effect plugins for TongCut (slice 11, blueprint
row 1.12). A plugin describes effects; TongCut compiles them
through the same fragment builder preview (FFmpeg graph
still) and export share, so preview = export by construction.

## Security contract — read first

- **No dynamic code loading, ever.** A plugin descriptor is
  data: an id, a version, typed parameters, and a graph
  template made of allowlisted operations with bounded
  numeric bindings. Project files record only plugin id +
  version + effect id + parameter values.
- There is deliberately **no raw FFmpeg filter op**, no file
  path, no shell argument and no code field anywhere in the
  API. Unknown ops/slots/parameters, out-of-range values and
  non-finite bindings are refused at registration/validation
  time (fail closed), never clamped or dropped silently.
- Plugins register in code at app start
  (`buildEffectPluginRegistry()` in
  `apps/tongcut/lib/editor/effect_plugin.dart`). Nothing is
  loaded from project files, plugin files or the network.
  A future downloadable-plugin system would need its own
  owner-approved design; this API is the surface it would
  target, with descriptors validated exactly as here.

## Descriptor shape (tongcut_core `effect_plugin.dart`)

- `EffectPluginDescriptor`: reverse-domain `id`
  (e.g. `app.tongcut.sample`), `version` (`x.y.z`),
  `displayName`, `vendor`, `apiVersion`, `effects`.
- `PluginEffectDescriptor`: `id`, `label`, `description`,
  `params`, `graph`, `capabilities`
  (`PluginCapability.videoEffect`).
- `PluginParamDescriptor`: `id`, `label`, `type`
  (`number` / `integer` / `boolean` / `choice`), `default`,
  `min`/`max` for numeric, `options` for choice. Stored
  values are type/range-checked on every resolve.
- `PluginGraphOp`: `kind` + `bindings`. A binding is
  `constant + scale * paramValue` for a named slot.

Allowlisted ops and slots (safe ranges enforced by the
compiler; see `pluginOpSlots` in core):

| Op | Slots | Compiles to |
|---|---|---|
| `hueSaturation` | hueDegrees −180..180, saturation 0..3 | `hue` |
| `warmth` | amount −1..1 | `colorbalance` |
| `blur` | sigma 0..50 | `gblur` |
| `sharpen` | amount 0..3 | `unsharp` |
| `vignette` | angleDivisor 2..12 | `vignette` |
| `rgbShift` | pixels −64..64 | `rgbashift` |
| `pixelate` | block 1..64 | `pixelize` |
| `screenGlow` | sigma 0..50, opacity 0..1 | split + `gblur` + screen `blend` |
| `invertMix` | opacity 0..1 | split + `lutrgb` negate + normal `blend` |

All filters are LGPL-clean core libavfilter (no GPL
`eq`/`boxblur`/`hqdn3d`/`negate`).

## Version negotiation

- Host supports API **1.0** (`EffectPluginRegistry
  .supportedApiVersion`). A plugin written against a
  different API major, or a newer minor, is incompatible and
  registration refuses it loudly at startup.
- A project records the plugin version it applied. If the
  installed plugin is a different version, the effect still
  resolves (parameters re-validated; unknown stored
  parameters refuse) and labels say which version applied
  vs which was recorded.
- **Missing plugin** (id not registered) or unknown effect
  id is an honest labelled state: preview layers show
  `plugin-missing:<id>`, the Effects sheet lists it as
  not-applied, and export refuses naming the plugin until
  the effect is removed or the plugin installed. Never a
  silent drop, never a guessed substitute.

## Applying effects

- Clip property `pluginEffects`: `[{pluginId, pluginVersion,
  effectId, params}]`, stackable in order, undoable via
  `EditorController.setSelectedPluginEffect` /
  `removeSelectedPluginEffect`, or as a timed effect range
  via `addPluginEffectRangeClip`. Applies to base video,
  overlay, sticker-media and effect-range clips (same
  surfaces as the effect library); stored elsewhere it warns
  at export and is not applied. Adjustment layers refuse
  plugin/library stacks (grade owns the layer).
- Order vs other effects: library stack first, then plugin
  stack, after mask/chroma on the base clip — identical in
  preview graph still and export.

## Sample plugin

`app.tongcut.sample` v1.0.0 (TongCut's own code, MIT):
**Lemon glow** (warmth + saturation + screen glow; params
`warmth`, `glow`) and **Soft vignette** (param `strength`).
It exists to prove registration, typed params, graph
compile and preview=export through the public surface, and
is usable in Effects → Effect plugins.
