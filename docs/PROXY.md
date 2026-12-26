# TongCut generated proxy files

Proxy slice on main `095ec5bf` (Settings #110 merged): the
Settings proxy-editing toggle now generates real proxy files
in-app, not only a preview scale. Code:
`apps/tongcut/lib/preview/proxy_media.dart` (`ProxyManager`),
wired in `EditorController` + editor status bar; policy/args/
guard from K4 `packages/tongcut_assets` (`docs/K4_ASSETS_PROXY.md`).

## Behaviour

- **Eligible sources**: moving video with long side above
  1920px (above 1080p-class, incl. 4K), or above 60 fps, or
  above 50 Mbit/s. 1080p-and-below sources keep preview-scale
  behaviour only; no proxy file is generated for them.
- **Generation**: on import (toggle on) and when the toggle is
  switched on for already-imported media, in the background via
  the same `MediaGateway` FFmpeg the app bundles per platform
  (Android jniLibs, iOS in-process frameworks, desktop bundle;
  system FFmpeg only as the desktop dev fallback). Policy: mid
  960-long-side/30 fps on Android/iOS, desktop 1280/60.
  Encoder: the platform bundled H.264 encoder when LGPL-allowed
  (MediaCodec / VideoToolbox / libopenh264), otherwise `mpeg4`;
  GPL encoders (libx264/libx265) are never selected.
- **Progress/cancel**: editor status bar shows percent +
  progress bar + Cancel proxy. Cancel/failure deletes the
  `.part` partial, records the reason in the status line, and
  preview keeps using the original (fail-closed).
- **Cache**: `<drafts-parent>/cache/proxies/` in the app (temp
  `tongcut-proxy-cache` fallback when no drafts root is wired).
  Both are inside Settings cache-clear scope; clearing deletes
  proxies + sidecars, never drafts/imports/exports/settings,
  and proxies regenerate when next needed.
- **Hash-keyed**: file name is SHA-256 over source size, probed
  shape and sampled head/middle/tail chunks (256 KiB each; a
  full hash of a multi-GB clip would stall import — sampling is
  the documented trade-off). Changed content lands on a new key.
  An existing proxy is reused only after its sidecar key matches
  and a fresh ffprobe validates dimensions/duration/fps/
  smaller-than-source; corrupt/stale entries are deleted and
  regenerated, never previewed.
- **Preview uses proxy, export original**: preview frame
  extraction, transition frames and the Android decoder texture
  read the ready proxy when the toggle is on (original otherwise,
  and while generating). The export planner reads `asset.uri`
  (original) by construction, and `assertExportUsesOriginals`
  refuses an export whose input is a known proxy or lives in
  the proxy cache. Preview audio still renders from originals
  (audio decode is cheap; parity rules unchanged).
- Generation encodes to `<key>.part.mp4` and promotes by rename
  only after the result probes valid (exact plan dimensions,
  duration within tolerance); the sidecar `<key>.json` records
  key/dimensions/fps/duration/encoder.

## Proven (local Linux host, synthetic real FFmpeg)

`apps/tongcut/test/proxy_media_test.dart` — 8/8 pass, 0 fail,
0 skip: eligibility thresholds; cancel/failure delete partials
and keep preview on the original (fake gateway, deterministic);
export guard; cache clear covers `cache/proxies` + temp
fallback; real-FFmpeg 2560x1440 synthetic clip → 1280x720
hash-keyed proxy (sidecar, no `.part` left, progress reported,
ffprobe-verified dimensions/duration), preview selection on/off,
validated reuse without regeneration, corrupt cache regenerated,
changed source rekeys; controller import→generate (toggle off =
no generation, toggle on = generation), preview frame, export
succeeds; Settings text states proxies are generated.

## NOT RUN / not claimed

- On-device generation (Android/iOS hardware encode, thermal,
  storage pressure) and low-end preview smoothness/fps: NOT RUN.
- Real 4K camera footage (host proof is synthetic 2560x1440;
  K4's earlier synthetic 4K host proof stands as recorded).
- Proxy for overlay/PiP/additional-video layers beyond the
  preview clip + transition incoming clip; preview-audio from
  proxy; automatic cache eviction/size cap (manual clear only).
