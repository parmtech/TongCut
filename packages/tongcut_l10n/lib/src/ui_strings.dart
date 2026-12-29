/// Full UI string catalog (slice 13): every user-facing string in the
/// app, keyed by its English source template, with Punjabi (Gurmukhi)
/// and Hindi (Devanagari) translations for every entry.
///
/// Why source-keyed: the app grew ~1,200 user-facing strings outside
/// the original 82-key [L10nKey] catalog (tool sheets, status lines,
/// preset names, warnings). Source templates (`'Imported {0}'`) keep
/// call sites readable, let the coverage test scan app source for
/// `context.t('...')` literals and prove each one exists here, and
/// let already-rendered controller status lines be localised at the
/// display site by template matching ([UiStrings.strict]) without
/// changing controller logic or its English test assertions.
///
/// No silent English fallback: in Punjabi/Hindi mode a missing entry
/// renders an honest marker (`⟦?⟧ <source>`) instead of quietly
/// showing English, and the catalog parity test fails. The only
/// pass-through is [UiStrings.known] for user content (project/clip/
/// template names the user typed), where an unknown string is the
/// user's own words, not untranslated UI chrome.
///
/// Translations are a competent first pass and still need a
/// native-speaker review before release (external gate, NOT RUN).
library;

import 'locale.dart';
import 'ui_catalog_data.dart';

/// One catalog entry: English source template plus PA/HI templates.
/// Placeholders are `{0}`, `{1}`, ... in every locale (tested).
typedef UiStringEntry = ({String pa, String hi});

/// Locale-bound access to the full UI catalog.
class UiStrings {
  const UiStrings(this.locale);

  final TongLocale locale;

  static final Map<String, String> _strictCache = <String, String>{};
  static List<(RegExp, String, UiStringEntry)>? _templates;

  /// Localises [source] (an English template from the catalog) with
  /// positional [args] substituted into `{0}`, `{1}`, ...
  ///
  /// English returns the substituted source. Punjabi/Hindi return the
  /// catalog translation, or the honest missing marker when the entry
  /// is absent (a bug the coverage test must catch, never a silent
  /// English fallback).
  String call(String source, [List<Object?> args = const <Object?>[]]) {
    if (locale == TongLocale.en) return _substitute(source, args);
    final entry = uiStringCatalog[source];
    if (entry == null) return '⟦?⟧ ${_substitute(source, args)}';
    return _substitute(
      locale == TongLocale.pa ? entry.pa : entry.hi,
      args,
    );
  }

  /// Localises an already-rendered string (controller status,
  /// warnings, share results) by exact or template match against the
  /// catalog. Captured arguments that are themselves catalog entries
  /// (e.g. a nested English phrase) are translated recursively;
  /// user/technical argument text (file names, FFmpeg reasons) is
  /// preserved verbatim inside the translated frame.
  ///
  /// No match in PA/HI mode returns the honest marker plus the
  /// original, so untranslated technical detail stays visible and
  /// labelled instead of silently passing as localised.
  String strict(String rendered) {
    if (locale == TongLocale.en || rendered.isEmpty) return rendered;
    final cacheKey = '${locale.code}\u0000$rendered';
    final cached = _strictCache[cacheKey];
    if (cached != null) return cached;
    final result = _strictUncached(rendered);
    if (_strictCache.length > 512) _strictCache.clear();
    _strictCache[cacheKey] = result;
    return result;
  }

  String _strictUncached(String rendered) {
    final exact = uiStringCatalog[rendered];
    if (exact != null) {
      return locale == TongLocale.pa ? exact.pa : exact.hi;
    }
    for (final (pattern, _, entry) in _templatePatterns()) {
      final match = pattern.firstMatch(rendered);
      if (match == null) continue;
      final args = <Object?>[
        for (var i = 1; i <= match.groupCount; i++)
          _translateCapture(match.group(i) ?? ''),
      ];
      return _substitute(
        locale == TongLocale.pa ? entry.pa : entry.hi,
        args,
      );
    }
    return '⟦?⟧ $rendered';
  }

  /// Localises a built-in label/name when it is a known catalog entry
  /// (preset, track, effect and asset names), otherwise returns it
  /// unchanged. For values that may be user content: an unknown
  /// string is the user's own name, not untranslated chrome.
  String known(String value) {
    if (locale == TongLocale.en || value.isEmpty) return value;
    final exact = uiStringCatalog[value];
    if (exact != null) {
      return locale == TongLocale.pa ? exact.pa : exact.hi;
    }
    // Template-shaped built-ins (e.g. 'Beat 3', 'Slot 2 — add media').
    final result = _strictUncached(value);
    return result.startsWith('⟦?⟧') ? value : result;
  }

  String _translateCapture(String capture) {
    final exact = uiStringCatalog[capture];
    if (exact != null) {
      return locale == TongLocale.pa ? exact.pa : exact.hi;
    }
    // Nested English phrases inside a captured argument (e.g.
    // '(video, 0:06, copied into project storage)') translate in
    // place; user/technical text around them is preserved.
    var result = capture;
    for (final phrase in _nestedPhrases()) {
      if (result.contains(phrase.key)) {
        result = result.replaceAll(
          phrase.key,
          locale == TongLocale.pa ? phrase.value.pa : phrase.value.hi,
        );
      }
    }
    return result;
  }

  static List<MapEntry<String, UiStringEntry>>? _phrases;

  /// Catalog phrases (no placeholders, at least two words) that can
  /// appear nested inside a status argument, longest first.
  static List<MapEntry<String, UiStringEntry>> _nestedPhrases() {
    final existing = _phrases;
    if (existing != null) return existing;
    final built = uiStringCatalog.entries
        .where((e) => !e.key.contains('{') && e.key.contains(' '))
        .toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    _phrases = built;
    return built;
  }

  static String _substitute(String template, List<Object?> args) {
    var result = template;
    for (var i = 0; i < args.length; i++) {
      result = result.replaceAll('{$i}', '${args[i] ?? ''}');
    }
    return result;
  }

  /// Compiled template patterns, longest literal first so specific
  /// templates win over generic ones with the same prefix.
  static List<(RegExp, String, UiStringEntry)> _templatePatterns() {
    final existing = _templates;
    if (existing != null) return existing;
    final entries = uiStringCatalog.entries
        .where(
          (e) =>
              e.key.contains('{') &&
              // Skip punctuation-only fragments ('{0}: {1}{2}'):
              // they would false-match arbitrary technical text.
              e.key.replaceAll(RegExp(r'\{\d+\}'), '').trim().length >= 4,
        )
        .toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    final built = <(RegExp, String, UiStringEntry)>[
      for (final e in entries)
        (
          RegExp(
            '^${e.key.split(RegExp(r'\{\d+\}')).map(RegExp.escape).join('(.+?)')}\$',
            dotAll: true,
          ),
          e.key,
          e.value,
        ),
    ];
    _templates = built;
    return built;
  }
}

/// Number of entries in the full UI catalog.
int get uiStringCatalogCount => uiStringCatalog.length;
