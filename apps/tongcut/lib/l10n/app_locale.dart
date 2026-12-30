import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import '../design/tokens.dart';
import '../editor/native_media_bridge.dart';
import '../home/drafts_directory.dart';
import '../settings/app_settings.dart';

/// EN / PA (Gurmukhi) / HI (Devanagari) UI language wiring (N4c).
///
/// The string catalog itself is `tongcut_l10n` (82 keys × 3 locales,
/// script-aware fallback to English); this file is the app layer the
/// package deliberately left out: the live [AppLocaleController] the
/// shell listens to, persistence of the user's choice, the bundled
/// font family each script renders with, and the language switcher
/// sheet. Translations still need a native-speaker review before
/// release — the sheet says so instead of pretending otherwise.
///
/// Fonts are the bundled OFL pack already in the app (K2): Noto Sans
/// (Latin), Noto Sans Gurmukhi, Noto Sans Devanagari. The active
/// locale's family is primary and the other two are always in the
/// fallback chain, so mixed-script UI (a Punjabi project name inside
/// English chrome, an English caption under Punjabi chrome) renders
/// with real glyphs instead of tofu.

/// Bundled font family that carries [locale]'s script.
String fontFamilyForLocale(TongLocale locale) => switch (locale) {
  TongLocale.en => 'Noto Sans',
  TongLocale.pa => 'Noto Sans Gurmukhi',
  TongLocale.hi => 'Noto Sans Devanagari',
};

/// Every bundled UI family, [locale]'s first. Used as the fallback
/// chain under the primary family so no script renders as tofu.
List<String> fontFallbackForLocale(TongLocale locale) => [
  for (final candidate in TongLocale.values)
    if (candidate != locale) fontFamilyForLocale(candidate),
];

/// Live UI-language state for the app shell.
///
/// [initial] is the starting locale (saved choice, else OS locale
/// resolved through the catalog's script-aware rules, else English).
/// When [settingsFile] is given, [setLocale] persists the choice
/// there as JSON (`{"languageTag": "pa-Guru"}`) so it survives
/// restarts; a failed write keeps the in-session switch and records
/// [persistenceError] for the sheet to show — never a silent loss.
class AppLocaleController extends ChangeNotifier {
  AppLocaleController({TongLocale initial = TongLocale.en, this.settingsFile})
    : _locale = initial;

  /// Where the choice is persisted, or null for session-only (tests).
  final File? settingsFile;

  TongLocale _locale;

  /// The active UI locale.
  TongLocale get locale => _locale;

  /// Catalog strings bound to [locale] (English fallback per key).
  Strings get strings => Strings(_locale);

  /// Flutter [Locale] for `MaterialApp.locale`, so framework widgets
  /// (date/number formats, text direction, semantics) follow too.
  Locale get flutterLocale => Locale(_locale.code);

  String? _persistenceError;

  /// Why the last persist failed, or null when it succeeded / no
  /// settings file is configured.
  String? get persistenceError => _persistenceError;

  /// Switches the UI language now and persists the choice.
  void setLocale(TongLocale locale) {
    if (locale == _locale && _persistenceError == null) return;
    _locale = locale;
    _persist();
    notifyListeners();
  }

  void _persist() {
    final file = settingsFile;
    if (file == null) return;
    try {
      // Merge into the shared settings file (export defaults,
      // proxy, autosave live there too) atomically, so switching
      // language never erases the other settings.
      mergeSettingsJson(file, {'languageTag': _locale.languageTag});
      _persistenceError = null;
    } on Object catch (e) {
      _persistenceError =
          'Language switched for this session, but saving the '
          'choice failed: $e';
    }
  }

  /// Reads a saved language tag from [file]; null when the file is
  /// absent, unreadable, malformed, or names an unsupported locale
  /// (the caller then falls back to the OS locale / English).
  static TongLocale? readSavedLocale(File file) {
    try {
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      return TongLocale.tryParse(decoded['languageTag'] as String?);
    } on Object {
      return null;
    }
  }

  /// Starting locale: saved choice wins, then the OS preference list
  /// resolved script-aware (`pa-Arab` does not get Gurmukhi), then
  /// English.
  static TongLocale resolveInitial({
    TongLocale? saved,
    Iterable<String?> osPreferences = const [],
  }) => saved ?? TongLocale.resolve(osPreferences);
}

/// Settings file next to the drafts directory (app-support on
/// mobile, `$HOME/.tongcut/` on desktop — the same persistent root
/// drafts use, never a temp folder). Throws when that root cannot be
/// resolved; `main` catches and runs session-only rather than
/// blocking startup on a language preference.
/// [bridge] lets `main()` pass the iOS bridge it already created
/// at startup (PR #142 round 3) so drafts resolution reuses its
/// memoized nativePaths result instead of a second channel call;
/// null keeps the previous behaviour (bridge created on demand).
Future<File> resolveLocaleSettingsFile({
  NativeMediaBridge? bridge,
}) async {
  final drafts = await resolveDraftsDirectory(bridge: bridge);
  return File('${drafts.parent.path}/tongcut-settings.json');
}

/// Makes the [AppLocaleController] available to the widget tree and
/// rebuilds dependents when the language changes.
class TongCutLocaleScope extends InheritedNotifier<AppLocaleController> {
  const TongCutLocaleScope({
    super.key,
    required AppLocaleController controller,
    required super.child,
  }) : super(notifier: controller);

  /// The controller, or null outside the app shell (isolated widget
  /// tests pump screens without it and get English strings).
  static AppLocaleController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<TongCutLocaleScope>()
      ?.notifier;
}

extension TongCutStringsContext on BuildContext {
  /// Catalog strings for the active UI language (English when no
  /// scope is present, e.g. an isolated screen in a widget test).
  Strings get strings =>
      TongCutLocaleScope.maybeOf(this)?.strings ?? const Strings(TongLocale.en);

  /// Shorthand for `strings[key]`.
  String tr(L10nKey key) => strings[key];

  /// Full UI catalog (slice 13): localises an English source
  /// template with positional args. Missing entry in PA/HI mode is
  /// an honest marker, never silent English (coverage-tested).
  String t(String source, [List<Object?> args = const <Object?>[]]) =>
      UiStrings(uiLocale)(source, args);

  /// Localises an already-rendered controller status/warning line
  /// by catalog template match (see [UiStrings.strict]).
  String tStrict(String rendered) => UiStrings(uiLocale).strict(rendered);

  /// Localises a built-in preset/track/asset name when known;
  /// user-typed names pass through unchanged.
  String tKnown(String value) => UiStrings(uiLocale).known(value);

  /// The active UI locale (English without a scope).
  TongLocale get uiLocale =>
      TongCutLocaleScope.maybeOf(this)?.locale ?? TongLocale.en;
}

/// Settings sheet with the real EN/PA/HI language switcher (N4c).
///
/// This replaces the old "Settings — coming in S17" placeholder for
/// the part that is actually built: language. Other settings are
/// not claimed here. Each option is labelled in its own script and
/// rendered in its own bundled font, so the Gurmukhi/Devanagari
/// names are legible whatever the current UI language is.
void showLanguageSettingsSheet(
  BuildContext context,
  AppLocaleController controller,
) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.72,
      child: LanguageSettingsSheet(controller: controller),
    ),
  );
}

class LanguageSettingsSheet extends StatelessWidget {
  const LanguageSettingsSheet({super.key, required this.controller});

  final AppLocaleController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final strings = controller.strings;
        return SafeArea(
          child: Padding(
            key: const Key('language-settings-sheet'),
            padding: const EdgeInsets.all(TcSpacing.md),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          strings[L10nKey.settings],
                          style: TcType.headline,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: strings[L10nKey.close],
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: TcSpacing.sm),
                  Text(strings[L10nKey.language], style: TcType.title),
                  const SizedBox(height: TcSpacing.sm),
                  for (final locale in TongLocale.values)
                    Card(
                      child: ListTile(
                        key: Key('language-option-${locale.code}'),
                        leading: Icon(
                          locale == controller.locale
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          color: TcColors.matteLemon,
                        ),
                        title: Text(
                          locale.nativeName,
                          style: TextStyle(
                            fontFamily: fontFamilyForLocale(locale),
                            fontFamilyFallback: fontFallbackForLocale(locale),
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: TcColors.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          '${locale.englishName} · ${locale.scriptName} · '
                          '${locale.languageTag}',
                          style: TcType.caption,
                        ),
                        selected: locale == controller.locale,
                        onTap: () => controller.setLocale(locale),
                      ),
                    ),
                  const SizedBox(height: TcSpacing.md),
                  // Honest scope: the full UI catalog switches now
                  // (slice 13, no English fallback), but wording
                  // has not had a native-speaker review yet.
                  Text(
                    context.t(
                      'Punjabi (Gurmukhi) and Hindi (Devanagari) strings come from TongCut\'s own catalog and render with the bundled Noto fonts. They still need a native-speaker review before release; every UI label comes from the catalog with no English fallback.',
                    ),
                    key: Key('language-honest-note'),
                    style: TcType.caption,
                  ),
                  if (controller.persistenceError != null) ...[
                    const SizedBox(height: TcSpacing.sm),
                    Text(
                      context.tStrict(controller.persistenceError!),
                      key: const Key('language-persistence-error'),
                      style: TcType.caption,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
