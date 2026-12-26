import 'package:material_ui/material_ui.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import 'design/theme.dart';
import 'l10n/app_locale.dart';
import 'screens/home_screen.dart';

/// App entry: resolves the saved UI language (else the OS locale,
/// script-aware, else English) before first frame so the shell
/// never flashes the wrong language. A settings file that cannot
/// be located must not block startup — the switcher then works
/// session-only and says so when a save fails.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLocaleController controller;
  try {
    final settingsFile = await resolveLocaleSettingsFile();
    controller = AppLocaleController(
      initial: AppLocaleController.resolveInitial(
        saved: AppLocaleController.readSavedLocale(settingsFile),
        osPreferences: WidgetsBinding.instance.platformDispatcher.locales.map(
          (locale) => locale.toLanguageTag(),
        ),
      ),
      settingsFile: settingsFile,
    );
  } on Object {
    controller = AppLocaleController(
      initial: TongLocale.resolve(
        WidgetsBinding.instance.platformDispatcher.locales.map(
          (locale) => locale.toLanguageTag(),
        ),
      ),
    );
  }
  runApp(TongCutApp(localeController: controller));
}

/// TongCut app shell (S4 design system + home/editor shell).
/// Feature slices S5+ build on this; see docs/BLUEPRINT.md.
///
/// N4c: EN/PA/HI language wiring — `MaterialApp.locale` +
/// framework localization delegates follow [localeController],
/// catalog strings come from `tongcut_l10n`, and the whole tree
/// renders with the active script's bundled Noto family (the other
/// two families stay in the fallback chain for mixed-script text).
class TongCutApp extends StatefulWidget {
  const TongCutApp({super.key, this.localeController, this.home});

  /// Injectable for tests; defaults to an English session
  /// controller so isolated pumps never touch the filesystem.
  final AppLocaleController? localeController;

  /// Injectable home for tests/screenshots; defaults to [HomeScreen].
  final Widget? home;

  @override
  State<TongCutApp> createState() => _TongCutAppState();
}

class _TongCutAppState extends State<TongCutApp> {
  late final AppLocaleController _localeController;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.localeController == null;
    _localeController = widget.localeController ?? AppLocaleController();
  }

  @override
  void dispose() {
    if (_ownsController) _localeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _localeController,
      builder: (context, _) {
        final locale = _localeController.locale;
        return TongCutLocaleScope(
          controller: _localeController,
          child: MaterialApp(
            title: 'TongCut',
            debugShowCheckedModeBanner: false,
            theme: tongCutTheme(
              fontFamily: fontFamilyForLocale(locale),
              fontFamilyFallback: fontFallbackForLocale(locale),
            ),
            locale: _localeController.flutterLocale,
            supportedLocales: [
              for (final candidate in TongLocale.values) Locale(candidate.code),
            ],
            // material_ui's delegates cover Material + Cupertino +
            // Widgets and support pa/hi (the framework Cupertino
            // delegate does not support Punjabi).
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (context, child) => DefaultTextStyle.merge(
              style: TextStyle(
                fontFamily: fontFamilyForLocale(locale),
                fontFamilyFallback: fontFallbackForLocale(locale),
              ),
              child: child ?? const SizedBox.shrink(),
            ),
            home: widget.home ?? const HomeScreen(),
          ),
        );
      },
    );
  }
}
