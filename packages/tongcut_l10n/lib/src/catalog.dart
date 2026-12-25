/// String lookup with locale fallback, placeholder substitution and
/// completeness reporting.
library;

import 'locale.dart';
import 'strings.dart';

/// A set of per-locale string tables with fallback lookup.
///
/// The shipped catalog is [StringCatalog.tongCut]. A custom catalog can
/// be injected in tests (or by a future remote/override table) to prove
/// the fallback behaviour when a translation is missing.
class StringCatalog {
  /// Creates a catalog from [tables] (locale → key → string).
  const StringCatalog(this.tables);

  /// The shipped English / Punjabi / Hindi catalog.
  static const StringCatalog tongCut = StringCatalog(tongCutStrings);

  /// Locale → key → string. May be partial; lookup falls back.
  final Map<TongLocale, Map<L10nKey, String>> tables;

  /// Raw value for [key] in exactly [locale], with no fallback.
  ///
  /// Returns `null` when the locale table or the key is absent, or when
  /// the stored value is empty/whitespace (an empty translation is a
  /// missing translation, never something to show the user).
  String? raw(TongLocale locale, L10nKey key) {
    final value = tables[locale]?[key];
    if (value == null || value.trim().isEmpty) return null;
    return value;
  }

  /// Resolves [key] for [locale], walking [TongLocale.fallbackChain]:
  /// the requested locale first, then English.
  ///
  /// Returns `null` only when no locale in the chain has the key, which
  /// for the shipped catalog cannot happen (completeness-tested).
  String? lookup(TongLocale locale, L10nKey key) {
    for (final candidate in locale.fallbackChain) {
      final value = raw(candidate, key);
      if (value != null) return value;
    }
    return null;
  }

  /// Which locale in the fallback chain actually supplied [key] for
  /// [locale], or `null` when none did. Useful for QA/debug overlays
  /// that flag strings silently showing in English.
  TongLocale? resolvedLocale(TongLocale locale, L10nKey key) {
    for (final candidate in locale.fallbackChain) {
      if (raw(candidate, key) != null) return candidate;
    }
    return null;
  }

  /// Keys missing (absent or empty) from exactly [locale]'s table.
  List<L10nKey> missingKeys(TongLocale locale) => <L10nKey>[
        for (final key in L10nKey.values)
          if (raw(locale, key) == null) key,
      ];

  /// Keys whose value in [locale] is present but empty/whitespace.
  List<L10nKey> emptyKeys(TongLocale locale) => <L10nKey>[
        for (final key in L10nKey.values)
          if (tables[locale]?[key] != null &&
              tables[locale]![key]!.trim().isEmpty)
            key,
      ];

  /// Fraction of keys present and non-empty in [locale], 0.0–1.0.
  double completeness(TongLocale locale) =>
      (L10nKey.values.length - missingKeys(locale).length) /
      L10nKey.values.length;

  /// True when every locale has every key with a non-empty value.
  bool get isComplete =>
      TongLocale.values.every((locale) => missingKeys(locale).isEmpty);

  /// Human-readable per-locale completeness, one line per locale.
  ///
  /// Example: `pa (Punjabi): 82/82 (100.0%)`.
  List<String> completenessReport() => <String>[
        for (final locale in TongLocale.values)
          '${locale.code} (${locale.englishName}): '
              '${L10nKey.values.length - missingKeys(locale).length}'
              '/${L10nKey.values.length} '
              '(${(completeness(locale) * 100).toStringAsFixed(1)}%)',
      ];
}

/// Locale-bound string access for the UI layer.
///
/// ```dart
/// final strings = Strings(TongLocale.pa);
/// strings[L10nKey.newProject]; // ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ
/// strings.tr(L10nKey.clipsSelected, {'count': 3});
/// ```
class Strings {
  /// Creates accessors for [locale], optionally over a custom [catalog].
  const Strings(this.locale, {this.catalog = StringCatalog.tongCut});

  /// Creates accessors by resolving OS [preferences] (e.g. `['pa-IN']`).
  factory Strings.fromPreferences(
    Iterable<String?> preferences, {
    StringCatalog catalog = StringCatalog.tongCut,
  }) =>
      Strings(TongLocale.resolve(preferences), catalog: catalog);

  /// The active locale.
  final TongLocale locale;

  /// The catalog being read.
  final StringCatalog catalog;

  /// The string for [key], with English fallback.
  ///
  /// Throws [StateError] if no locale in the chain has the key: that is
  /// a programming error (the shipped catalog is complete), and failing
  /// loudly in development beats showing a raw key to a user. Use
  /// [maybe] where a missing string must degrade gracefully.
  String operator [](L10nKey key) {
    final value = catalog.lookup(locale, key);
    if (value == null) {
      throw StateError(
        'No string for ${key.id} in ${locale.code} or fallback '
        '${TongLocale.fallback.code}',
      );
    }
    return value;
  }

  /// The string for [key], or `null` when absent everywhere.
  String? maybe(L10nKey key) => catalog.lookup(locale, key);

  /// The string for [key] with `{placeholder}` values substituted.
  ///
  /// Values are stringified. A placeholder with no supplied value is
  /// left visible as `{name}` so the bug is obvious in QA instead of
  /// silently rendering a blank; supplied values with no matching
  /// placeholder are ignored.
  String tr(L10nKey key, [Map<String, Object?> params = const {}]) {
    var result = this[key];
    params.forEach((name, value) {
      result = result.replaceAll('{$name}', '${value ?? ''}');
    });
    return result;
  }
}

/// Placeholder names (`{name}`) used by [template], in first-seen order.
List<String> placeholdersOf(String template) {
  final seen = <String>[];
  for (final match in RegExp(r'\{([A-Za-z][A-Za-z0-9_]*)\}').allMatches(
    template,
  )) {
    final name = match.group(1)!;
    if (!seen.contains(name)) seen.add(name);
  }
  return seen;
}
