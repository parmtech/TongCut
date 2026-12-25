# TongCut S17 — Accessibility + Punjabi/English/Hindi UI (local)

Local-only slice; nothing pushed to GitHub.

- `packages/tongcut_l10n/` — pure-Dart (zero-dependency) UI string
  catalog: 82 keys × English / Punjabi (Gurmukhi) / Hindi (Devanagari),
  script-aware locale parsing and English fallback, placeholder
  substitution, completeness reporting. See its README.
- `docs/ACCESSIBILITY.md` — accessibility checklist: screen-reader
  traversal plan per screen, large-text rules, computed Matte Lemon
  `#E8E277` on carbon `#121212` contrast (13.90:1; lemon-on-white
  1.35:1 is banned), 48 dp / 44 pt touch targets, acceptance gate.
  Device/screen-reader verification is **NOT RUN** yet.

Verify:

```sh
cd packages/tongcut_l10n
~/workspace/tools/dart-sdk/bin/dart analyze
~/workspace/tools/dart-sdk/bin/dart test/run_tests.dart
```

Out of scope for this slice: Flutter/UI wiring, font bundling, the S17
performance pass, and native-speaker translation review (still needed
before release).
