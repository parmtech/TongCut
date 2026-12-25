/// Supported UI locales and locale-tag parsing / fallback resolution.
///
/// TongCut S17 ships three UI languages:
///
/// * English (`en`, Latin script) — the source language and final fallback.
/// * Punjabi (`pa`, Gurmukhi script, `pa-Guru`).
/// * Hindi (`hi`, Devanagari script, `hi-Deva`).
///
/// Script matters: Punjabi written in Shahmukhi (`pa-Arab`, common for
/// `pa-PK`) is a different script from Gurmukhi, and romanised Hindi
/// (`hi-Latn`) is not Devanagari. Serving Gurmukhi/Devanagari strings to a
/// reader who asked for a different script would be wrong, so an explicit
/// unsupported script subtag resolves to *unsupported* (and then to the
/// English fallback) rather than silently matching on language alone.
/// A bare language tag (`pa`, `hi`) or a region-only tag (`pa-IN`,
/// `hi-IN`) is accepted: in India both default to Gurmukhi/Devanagari.
library;

/// A UI locale TongCut has a complete string catalog for.
enum TongLocale {
  /// English (Latin). Source language and final fallback.
  en(
    code: 'en',
    languageTag: 'en',
    englishName: 'English',
    nativeName: 'English',
    scriptCode: 'Latn',
    scriptName: 'Latin',
  ),

  /// Punjabi (Gurmukhi).
  pa(
    code: 'pa',
    languageTag: 'pa-Guru',
    englishName: 'Punjabi',
    nativeName: 'ਪੰਜਾਬੀ',
    scriptCode: 'Guru',
    scriptName: 'Gurmukhi',
  ),

  /// Hindi (Devanagari).
  hi(
    code: 'hi',
    languageTag: 'hi-Deva',
    englishName: 'Hindi',
    nativeName: 'हिन्दी',
    scriptCode: 'Deva',
    scriptName: 'Devanagari',
  );

  const TongLocale({
    required this.code,
    required this.languageTag,
    required this.englishName,
    required this.nativeName,
    required this.scriptCode,
    required this.scriptName,
  });

  /// ISO 639-1 language code: `en`, `pa` or `hi`.
  final String code;

  /// BCP 47 tag including the script this catalog is written in.
  final String languageTag;

  /// Language name in English, for settings lists and logs.
  final String englishName;

  /// Language name in its own script, for the language picker.
  final String nativeName;

  /// ISO 15924 script code: `Latn`, `Guru` or `Deva`.
  final String scriptCode;

  /// Human-readable script name.
  final String scriptName;

  /// All three shipped locales are left-to-right.
  ///
  /// Kept explicit so a future RTL locale (e.g. Shahmukhi Punjabi or
  /// Urdu) cannot be added without deciding layout mirroring.
  bool get isRightToLeft => false;

  /// The locale used when nothing requested is supported.
  static const TongLocale fallback = TongLocale.en;

  /// Parses one BCP 47 / POSIX-style tag (`en-US`, `pa_Guru_IN`, `hi-IN`)
  /// to a supported locale, or returns `null` when unsupported.
  ///
  /// Rules:
  /// * Case-insensitive; `_` and `-` separators are equivalent.
  /// * Region subtags are ignored (`en-AU` → [en], `pa-IN` → [pa]).
  /// * An explicit script subtag must match the catalog script
  ///   (`pa-Guru` → [pa], but `pa-Arab` → `null`; `hi-Deva` → [hi],
  ///   but `hi-Latn` → `null`; `en-Latn` → [en]).
  /// * Unknown languages, empty and malformed tags return `null`.
  static TongLocale? tryParse(String? tag) {
    if (tag == null) return null;
    final trimmed = tag.trim();
    if (trimmed.isEmpty) return null;
    // Strip POSIX modifiers/encodings such as `.UTF-8` or `@euro`.
    final core = trimmed.split(RegExp(r'[.@]')).first;
    final parts = core
        .split(RegExp(r'[-_]'))
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return null;
    final language = parts.first.toLowerCase();
    TongLocale? match;
    for (final locale in TongLocale.values) {
      if (locale.code == language) match = locale;
    }
    if (match == null) return null;
    // A 4-letter alphabetic subtag is a script subtag (ISO 15924).
    for (final part in parts.skip(1)) {
      if (part.length == 4 && RegExp(r'^[A-Za-z]{4}$').hasMatch(part)) {
        final script =
            '${part[0].toUpperCase()}${part.substring(1).toLowerCase()}';
        if (script != match.scriptCode) return null;
      }
    }
    return match;
  }

  /// Resolves an ordered preference list (e.g. the OS locale list) to the
  /// first supported locale, or [fallback] when none is supported.
  ///
  /// Unsupported entries are skipped, not fatal: `['fr-FR', 'pa-IN']`
  /// resolves to [pa], and `['pa-Arab', 'hi-IN']` resolves to [hi].
  static TongLocale resolve(Iterable<String?> preferences) {
    for (final preference in preferences) {
      final parsed = tryParse(preference);
      if (parsed != null) return parsed;
    }
    return fallback;
  }

  /// Ordered locales to try for a string in this locale: the locale
  /// itself first, then English (unless this already is English).
  ///
  /// String lookup walks this chain, so a key missing from Punjabi or
  /// Hindi degrades to the English string instead of showing a raw key.
  List<TongLocale> get fallbackChain => this == fallback
      ? const <TongLocale>[TongLocale.en]
      : <TongLocale>[this, fallback];
}
