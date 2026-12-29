/// Plain test runner (no package:test offline). Exit code non-zero on
/// any failure. Run: dart test/run_tests.dart
library;

import 'dart:io';

import 'package:tongcut_l10n/tongcut_l10n.dart';

int _passed = 0;
int _failed = 0;

void check(String name, bool condition) {
  if (condition) {
    _passed++;
  } else {
    _failed++;
    stdout.writeln('FAIL: $name');
  }
}

void checkEq(String name, Object? actual, Object? expected) {
  if (actual == expected) {
    _passed++;
  } else {
    _failed++;
    stdout.writeln('FAIL: $name (expected <$expected>, got <$actual>)');
  }
}

bool hasScript(String value, int lo, int hi) =>
    value.runes.any((r) => r >= lo && r <= hi);

// Unicode blocks: Gurmukhi U+0A00–U+0A7F, Devanagari U+0900–U+097F.
bool hasGurmukhi(String v) => hasScript(v, 0x0A00, 0x0A7F);
bool hasDevanagari(String v) => hasScript(v, 0x0900, 0x097F);
bool hasLatin(String v) => hasScript(v, 0x41, 0x5A) || hasScript(v, 0x61, 0x7A);

void main() {
  const catalog = StringCatalog.tongCut;

  // --- Catalog shape / completeness -----------------------------------
  checkEq('key count is 82', L10nKey.values.length, 82);
  check('at least ~60 keys', L10nKey.values.length >= 60);
  checkEq('three locales shipped', TongLocale.values.length, 3);
  check('catalog isComplete', catalog.isComplete);
  for (final locale in TongLocale.values) {
    checkEq('${locale.code} table has every key',
        tongCutStrings[locale]!.length, L10nKey.values.length);
    check('${locale.code} missingKeys empty',
        catalog.missingKeys(locale).isEmpty);
    check('${locale.code} emptyKeys empty', catalog.emptyKeys(locale).isEmpty);
    checkEq(
        '${locale.code} completeness 1.0', catalog.completeness(locale), 1.0);
  }
  checkEq('total strings 82x3',
      tongCutStrings.values.fold<int>(0, (sum, t) => sum + t.length), 246);
  check('completenessReport has 3 lines',
      catalog.completenessReport().length == 3);
  check('completenessReport shows 82/82',
      catalog.completenessReport().every((l) => l.contains('82/82')));

  // Every key: non-empty, trimmed, no double spaces, not the raw id.
  var allClean = true;
  for (final locale in TongLocale.values) {
    for (final key in L10nKey.values) {
      final v = tongCutStrings[locale]![key]!;
      if (v.trim().isEmpty ||
          v != v.trim() ||
          v.contains('  ') ||
          v == key.id) {
        allClean = false;
        stdout.writeln('  unclean: ${locale.code}/${key.id} = <$v>');
      }
    }
  }
  check('every string non-empty/trimmed/not raw id', allClean);

  // Key ids are unique and round-trip.
  checkEq('key ids unique', L10nKey.values.map((k) => k.id).toSet().length,
      L10nKey.values.length);
  check('fromId round-trips all keys',
      L10nKey.values.every((k) => L10nKey.fromId(k.id) == k));
  checkEq('fromId unknown is null', L10nKey.fromId('noSuchKey'), null);

  // --- Required editor terms (S17 brief) -------------------------------
  const required = <String>[
    'home',
    'newProject',
    'export',
    'timeline',
    'split',
    'trim',
    'text',
    'audio',
    'effects',
    'beauty',
    'captions',
    'settings',
    'projects',
    'templates',
    'preview',
    'play',
    'pause',
    'filters',
    'transitions',
    'stickers',
    'music',
    'voiceover',
    'makeup',
    'retouch',
    'share',
    'language',
    'accessibility',
    'undo',
    'redo',
    'save',
    'cancel',
    'delete',
    'duplicate',
    'rename',
    'crop',
    'rotate',
    'speed',
    'background',
    'overlay',
    'font',
    'volume',
    'mute',
    'resolution',
    'quality',
    'help',
    'searchProjects',
    'importMedia',
  ];
  check('all required editor terms exist',
      required.every((id) => L10nKey.fromId(id) != null));

  // --- Scripts ----------------------------------------------------------
  check(
      'every pa string contains Gurmukhi', paStrings.values.every(hasGurmukhi));
  check('every hi string contains Devanagari',
      hiStrings.values.every(hasDevanagari));
  check(
      'no pa string contains Devanagari', !paStrings.values.any(hasDevanagari));
  check('no hi string contains Gurmukhi', !hiStrings.values.any(hasGurmukhi));
  check('every en string contains Latin', enStrings.values.every(hasLatin));
  check('no en string contains Gurmukhi/Devanagari',
      !enStrings.values.any((v) => hasGurmukhi(v) || hasDevanagari(v)));
  check('pa differs from en for every key',
      L10nKey.values.every((k) => paStrings[k] != enStrings[k]));
  check('hi differs from en for every key',
      L10nKey.values.every((k) => hiStrings[k] != enStrings[k]));
  check('pa differs from hi for every key',
      L10nKey.values.every((k) => paStrings[k] != hiStrings[k]));

  // Spot-check headline strings (exact values).
  checkEq('en newProject', enStrings[L10nKey.newProject], 'New project');
  checkEq('pa newProject', paStrings[L10nKey.newProject], 'ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ');
  checkEq('hi newProject', hiStrings[L10nKey.newProject], 'नया प्रोजेक्ट');
  checkEq('pa timeline', paStrings[L10nKey.timeline], 'ਟਾਈਮਲਾਈਨ');
  checkEq('hi timeline', hiStrings[L10nKey.timeline], 'टाइमलाइन');
  checkEq('pa settings', paStrings[L10nKey.settings], 'ਸੈਟਿੰਗਾਂ');
  checkEq('hi settings', hiStrings[L10nKey.settings], 'सेटिंग');

  // --- Placeholder parity ----------------------------------------------
  var placeholdersMatch = true;
  for (final key in L10nKey.values) {
    final en = placeholdersOf(enStrings[key]!).toSet();
    final pa = placeholdersOf(paStrings[key]!).toSet();
    final hi = placeholdersOf(hiStrings[key]!).toSet();
    if (en.length != pa.length ||
        en.length != hi.length ||
        !en.containsAll(pa) ||
        !en.containsAll(hi)) {
      placeholdersMatch = false;
      stdout.writeln('  placeholder mismatch: ${key.id}');
    }
  }
  check('placeholder names match across locales', placeholdersMatch);
  checkEq('placeholdersOf finds name',
      placeholdersOf("Delete '{name}'?").join(','), 'name');
  checkEq('placeholdersOf none', placeholdersOf('Home').length, 0);
  checkEq(
      'placeholdersOf dedupes', placeholdersOf('{a} {b} {a}').join(','), 'a,b');

  // --- Locale metadata ---------------------------------------------------
  checkEq('en code/tag', '${TongLocale.en.code}/${TongLocale.en.languageTag}',
      'en/en');
  checkEq('pa tag', TongLocale.pa.languageTag, 'pa-Guru');
  checkEq('hi tag', TongLocale.hi.languageTag, 'hi-Deva');
  checkEq('pa native name', TongLocale.pa.nativeName, 'ਪੰਜਾਬੀ');
  checkEq('hi native name', TongLocale.hi.nativeName, 'हिन्दी');
  check('all shipped locales LTR',
      TongLocale.values.every((l) => !l.isRightToLeft));
  checkEq('fallback is en', TongLocale.fallback, TongLocale.en);

  // --- Locale parsing ------------------------------------------------------
  final parseCases = <String?, TongLocale?>{
    'en': TongLocale.en,
    'en-US': TongLocale.en,
    'en_AU': TongLocale.en,
    'EN-gb': TongLocale.en,
    'en-Latn': TongLocale.en,
    'en_US.UTF-8': TongLocale.en,
    'pa': TongLocale.pa,
    'pa-IN': TongLocale.pa,
    'pa-Guru': TongLocale.pa,
    'pa-Guru-IN': TongLocale.pa,
    'PA_guru_in': TongLocale.pa,
    'hi': TongLocale.hi,
    'hi-IN': TongLocale.hi,
    'hi-Deva-IN': TongLocale.hi,
    // Unsupported script for the language: not silently matched.
    'pa-Arab': null,
    'pa-PK-Arab': null,
    'hi-Latn': null,
    'en-Arab': null,
    // Unsupported language / malformed.
    'fr-FR': null,
    'ur-PK': null,
    '': null,
    '   ': null,
    null: null,
    '-': null,
  };
  parseCases.forEach((tag, expected) {
    checkEq('tryParse($tag)', TongLocale.tryParse(tag), expected);
  });

  // --- Preference resolution ---------------------------------------------
  checkEq('resolve first supported',
      TongLocale.resolve(['fr-FR', 'pa-IN', 'hi-IN']), TongLocale.pa);
  checkEq('resolve skips wrong script',
      TongLocale.resolve(['pa-Arab', 'hi-IN']), TongLocale.hi);
  checkEq('resolve empty -> en', TongLocale.resolve([]), TongLocale.en);
  checkEq('resolve all unsupported -> en',
      TongLocale.resolve(['fr', 'de-DE', null]), TongLocale.en);
  checkEq('resolve exact en', TongLocale.resolve(['en-AU']), TongLocale.en);

  // --- Fallback chains ------------------------------------------------------
  checkEq('en chain', TongLocale.en.fallbackChain.join(','), 'TongLocale.en');
  checkEq('pa chain', TongLocale.pa.fallbackChain.join(','),
      'TongLocale.pa,TongLocale.en');
  checkEq('hi chain', TongLocale.hi.fallbackChain.join(','),
      'TongLocale.hi,TongLocale.en');

  // --- Lookup over shipped catalog -----------------------------------------
  checkEq('lookup pa home', catalog.lookup(TongLocale.pa, L10nKey.home), 'ਘਰ');
  checkEq('lookup hi home', catalog.lookup(TongLocale.hi, L10nKey.home), 'घर');
  checkEq('resolvedLocale pa is pa',
      catalog.resolvedLocale(TongLocale.pa, L10nKey.home), TongLocale.pa);
  check(
      'lookup never null on shipped catalog',
      TongLocale.values.every(
          (l) => L10nKey.values.every((k) => catalog.lookup(l, k) != null)));

  // --- Fallback with a partial catalog --------------------------------------
  const partial = StringCatalog(<TongLocale, Map<L10nKey, String>>{
    TongLocale.en: <L10nKey, String>{
      L10nKey.home: 'Home',
      L10nKey.export: 'Export',
    },
    TongLocale.pa: <L10nKey, String>{
      L10nKey.home: 'ਘਰ',
      L10nKey.export: '   ', // empty translation counts as missing
    },
    // hi table absent entirely
  });
  checkEq('partial: pa present wins',
      partial.lookup(TongLocale.pa, L10nKey.home), 'ਘਰ');
  checkEq('partial: empty pa falls back to en',
      partial.lookup(TongLocale.pa, L10nKey.export), 'Export');
  checkEq('partial: absent hi falls back to en',
      partial.lookup(TongLocale.hi, L10nKey.home), 'Home');
  checkEq('partial: missing everywhere is null',
      partial.lookup(TongLocale.pa, L10nKey.timeline), null);
  checkEq('partial: resolvedLocale reports en fallback',
      partial.resolvedLocale(TongLocale.pa, L10nKey.export), TongLocale.en);
  checkEq('partial: raw empty is null',
      partial.raw(TongLocale.pa, L10nKey.export), null);
  check('partial: not complete', !partial.isComplete);
  check('partial: pa missing includes export',
      partial.missingKeys(TongLocale.pa).contains(L10nKey.export));
  check(
      'partial: pa emptyKeys is export only',
      partial.emptyKeys(TongLocale.pa).length == 1 &&
          partial.emptyKeys(TongLocale.pa).first == L10nKey.export);
  check(
      'partial: completeness between 0 and 1',
      partial.completeness(TongLocale.pa) > 0 &&
          partial.completeness(TongLocale.pa) < 1);
  checkEq(
      'partial: hi completeness 0', partial.completeness(TongLocale.hi), 0.0);

  // --- Strings accessor -------------------------------------------------------
  const pa = Strings(TongLocale.pa);
  checkEq('Strings pa []', pa[L10nKey.newProject], 'ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ');
  checkEq('Strings fromPreferences',
      Strings.fromPreferences(['pa-Guru-IN']).locale, TongLocale.pa);
  checkEq('Strings fromPreferences fallback',
      Strings.fromPreferences(['fr-FR']).locale, TongLocale.en);
  checkEq(
      'tr substitutes count (en)',
      const Strings(TongLocale.en).tr(L10nKey.clipsSelected, {'count': 3}),
      '3 clips selected');
  checkEq('tr substitutes count (pa)',
      pa.tr(L10nKey.clipsSelected, {'count': 3}), '3 ਕਲਿੱਪ ਚੁਣੀਆਂ ਗਈਆਂ');
  checkEq(
      'tr substitutes name (hi)',
      const Strings(TongLocale.hi)
          .tr(L10nKey.deleteProjectConfirm, {'name': 'Vlog'}),
      "क्या 'Vlog' हटाएँ?");
  checkEq(
      'tr missing param stays visible',
      const Strings(TongLocale.en).tr(L10nKey.clipsSelected),
      '{count} clips selected');
  checkEq('tr extra param ignored',
      const Strings(TongLocale.en).tr(L10nKey.home, {'unused': 'x'}), 'Home');
  checkEq('tr no-placeholder string unchanged', pa.tr(L10nKey.home), 'ਘਰ');

  const partialStrings = Strings(TongLocale.pa, catalog: partial);
  checkEq(
      'Strings partial falls back', partialStrings[L10nKey.export], 'Export');
  checkEq('Strings maybe missing is null',
      partialStrings.maybe(L10nKey.timeline), null);
  var threw = false;
  try {
    partialStrings[L10nKey.timeline];
  } on StateError {
    threw = true;
  }
  check('Strings [] throws StateError when absent everywhere', threw);

  // --- Full UI catalog (slice 13) -----------------------------------
  check('ui catalog >1400 entries', uiStringCatalogCount > 1400);
  var uiParity = true;
  for (final entry in uiStringCatalog.entries) {
    final placeholders =
        RegExp(r'\{\d+\}').allMatches(entry.key).map((m) => m.group(0)).toSet();
    for (final value in [entry.value.pa, entry.value.hi]) {
      final got =
          RegExp(r'\{\d+\}').allMatches(value).map((m) => m.group(0)).toSet();
      if (value.trim().isEmpty ||
          got.length != placeholders.length ||
          !got.containsAll(placeholders)) {
        uiParity = false;
        stdout.writeln('  ui parity: ${entry.key} -> $value');
      }
    }
  }
  check('ui catalog PA/HI parity + placeholders', uiParity);
  const uiPa = UiStrings(TongLocale.pa);
  check('ui pa Cancel is Gurmukhi', hasGurmukhi(uiPa('Cancel')));
  check('ui missing key is honest marker',
      uiPa('No such string xyz').startsWith('⟦?⟧'));
  check(
      'ui strict status localises',
      hasGurmukhi(uiPa.strict('Import media or add a sample clip to '
          'start editing.')));
  check('ui strict unmatched technical is marker',
      uiPa.strict('ffmpeg: Invalid data found').startsWith('⟦?⟧'));
  checkEq('ui known user content passes through', uiPa.known('My Wedding Film'),
      'My Wedding Film');
  check('ui known built-in translates',
      hasGurmukhi(uiPa.known('Untitled project')));

  stdout.writeln('passed: $_passed, failed: $_failed, '
      'total: ${_passed + _failed}');
  if (_failed > 0) exitCode = 1;
}
