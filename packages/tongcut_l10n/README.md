# tongcut_l10n (TongCut S17)

Pure-Dart UI string catalog for TongCut: English, Punjabi (Gurmukhi) and
Hindi (Devanagari). Zero dependencies; no Flutter, platform or network
types.

## Contents

- **82 keys × 3 locales = 246 strings** covering home/projects, editor
  and timeline tools (split, trim, speed, crop, filters, effects,
  transitions, overlay, stickers…), text/captions, audio, beauty,
  export/share, settings/accessibility, and common actions/dialogs.
  Editor loanwords standard in Punjabi/Hindi UI (ਟਾਈਮਲਾਈਨ / टाइमलाइन,
  ਐਕਸਪੋਰਟ / एक्सपोर्ट) are kept in local script.
- `TongLocale` — `en`, `pa` (`pa-Guru`), `hi` (`hi-Deva`), with native
  names (English / ਪੰਜਾਬੀ / हिन्दी).
- `TongLocale.tryParse` / `TongLocale.resolve` — BCP 47 parsing
  (`pa-Guru-IN`, `hi_IN`, `en-AU`…), region-insensitive, script-aware:
  `pa-Arab` (Shahmukhi) and `hi-Latn` are unsupported rather than
  silently served Gurmukhi/Devanagari, and resolution falls through an
  ordered preference list to English.
- `StringCatalog` — lookup with fallback chain (requested locale →
  English), empty-string-counts-as-missing, `missingKeys` /
  `completeness` / `completenessReport`, injectable tables for tests.
- `Strings` — locale-bound accessor with `{placeholder}` substitution
  (`clipsSelected`, `deleteProjectConfirm`, `exportingPercent`);
  missing parameters stay visible as `{name}` for QA.

## Usage

```dart
import 'package:tongcut_l10n/tongcut_l10n.dart';

final strings = Strings.fromPreferences(['pa-IN', 'en']);
strings[L10nKey.newProject]; // ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ
strings.tr(L10nKey.clipsSelected, {'count': 3});
```

## Verify

```sh
~/workspace/tools/dart-sdk/bin/dart analyze
~/workspace/tools/dart-sdk/bin/dart test/run_tests.dart
```

The plain test runner (no `package:test` offline) checks completeness
(every key in every locale, non-empty), script correctness (Gurmukhi in
`pa`, Devanagari in `hi`, no cross-script leakage), placeholder parity
across locales, locale parsing/resolution, and fallback behaviour with
a deliberately partial catalog.

## Not in this package / not verified

Flutter `Localizations` wiring, reading the OS locale, Gurmukhi/
Devanagari font bundling, number/date formatting, plural rules, and any
on-device screen-reader behaviour belong to the UI/platform layer and
are **NOT RUN** here. See `../../docs/ACCESSIBILITY.md`. Translations
are a first pass and need native-speaker review before release.
