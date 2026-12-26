# TongCut Settings screen

Real Settings screen (`apps/tongcut/lib/screens/settings_screen.dart`,
state in `apps/tongcut/lib/settings/app_settings.dart`), replacing
the language-only sheet (the sheet widget remains for compatibility;
home now opens the full screen).

## Sections

- **Language** — EN / PA (Gurmukhi) / HI (Devanagari), existing
  `AppLocaleController`, persisted, native names in bundled fonts.
  Native-speaker review still NOT RUN; labels without a catalog key
  stay English (stated on screen).
- **Export defaults** — format (all 9 codec/container options) +
  resolution tier (720p–4K), preselected in the export dialog
  (`initialFormatId`/`initialTier`); per-export change and the
  device encoder capability check still apply.
- **Editing** — proxy editing toggle (preview descriptor at half
  scale plus generated proxy files for large/4K sources in the
  cache, preview reads the proxy once ready; export always
  original/full quality — docs/PROXY.md) and autosave toggle
  (gates the debounced autosave snapshots; explicit save on
  leaving the editor always happens).
- **Storage** — measured drafts size and cache size; Clear cache
  (with confirmation) deletes only TongCut cache artefacts: the
  `<drafts-parent>/cache` dir (including generated proxies under
  `cache/proxies`) and TongCut temp files
  (`tongcut-preview-audio-*`, `tongcut-sample-*`, `tongcut-fonts`,
  `tongcut-proxy-cache`). Drafts, imports, exports and settings
  are never cleared; proxies regenerate when needed.
- **Accessibility** — respect-system-large-text toggle (default on;
  off pins text scale to 1.0), showing the current OS scale.
  Screen-reader traversal on devices remains NOT RUN.
- **Privacy** — offline, no account, no upload, no watermark, AI
  not included.
- **About** — version (asserted against pubspec by test) and
  expandable open-source licence notices (TongCut MIT, FFmpeg LGPL
  configuration, Noto/Bebas OFL with texts bundled in-app,
  Flutter/Dart BSD). Full record: docs/LICENCES.md.

## Persistence

One file, `tongcut-settings.json` beside drafts (app-support on
mobile). Language (`languageTag`) and settings keys are merged
atomically (write-then-rename) by both writers, so neither erases
the other. Corrupt/unknown values fall back field by field; a
failed write keeps the in-session value and shows the error.

## Honest limits

- Proxy files are generated in-app for large/4K sources
  (docs/PROXY.md); on-device generation and low-end smoothness
  NOT RUN.
- Cache clear covers the artefacts listed above; it is not a
  general app-data wipe and does not touch gallery/Photos exports.
- Device behaviour (persistence across restarts on hardware,
  large-text rendering, screen readers) NOT RUN.
