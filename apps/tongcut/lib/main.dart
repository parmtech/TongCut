import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import 'design/theme.dart';
import 'l10n/app_locale.dart';
import 'settings/app_settings.dart';
import 'settings/crash_reports.dart';
import 'screens/home_screen.dart';

/// App entry: resolves the saved UI language (else the OS locale,
/// script-aware, else English) before first frame so the shell
/// never flashes the wrong language. A settings file that cannot
/// be located must not block startup — the switcher then works
/// session-only and says so when a save fails.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // N6 headless launch smoke (CI app-binary proof,
  // docs/E2E_PROOF.md): with TONGCUT_HEADLESS_SMOKE=1 the app
  // writes a marker once the first frame has drawn, then exits
  // 0. Slice 15: TONGCUT_SMOKE_MARKER_FILE=<path> also writes
  // the marker to that file, for platforms where a GUI binary's
  // stdout is not capturable by CI (Windows GUI subsystem, iOS
  // simulator console). Unset in every normal launch.
  //
  // The post-frame callback is registered BEFORE the settings
  // await and runApp below, and a watchdog fails the smoke
  // loudly (exit 3, diagnostic on stderr) if no first frame is
  // drawn within 50s -- e.g. startup blocked on a platform
  // channel, as seen on the macOS CI runner (exit 124 timeout,
  // "Communicating on a dead channel", PR #142). The marker is
  // still written only after a real first frame; the watchdog
  // can only fail the proof, never fake it.
  // iOS simulator (PR #142, round 2): the env vars never armed
  // this hook even though Dart main() demonstrably ran (the
  // settings await below called nativePaths, creating
  // Documents/imports+exports) and AppDelegate setenv()d them
  // before super -- Platform.environment evidently does not see
  // them on that launch path. AppDelegate therefore also writes
  // the marker path to Documents/tongcut-smoke-config.txt when
  // (and only when) CI passes --tongcut-smoke-marker=<path>;
  // reading it here is synchronous, env-independent, and
  // consume-once (deleted on read, so a later normal launch of
  // the same install is never armed by a stale file). The proof
  // bar is unchanged: marker only after the first frame.
  final envSmoke = Platform.environment['TONGCUT_HEADLESS_SMOKE'] == '1';
  String? smokeMarkerFile =
      Platform.environment['TONGCUT_SMOKE_MARKER_FILE'];
  var smokeSource = envSmoke ? 'env' : 'none';
  if (!envSmoke && Platform.isIOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      final config = File('$home/Documents/tongcut-smoke-config.txt');
      try {
        if (config.existsSync()) {
          final path = config.readAsStringSync().trim();
          config.deleteSync();
          if (path.isNotEmpty) {
            smokeMarkerFile = path;
            smokeSource = 'config';
          }
        }
      } on Object {
        // Unreadable config: hook stays unarmed and CI fails
        // honestly on the missing marker, as before.
      }
    }
  }
  if (envSmoke || smokeSource == 'config') {
    // Diagnostic sidecar (never proof): proves Dart main()
    // reached the hook and names how it was armed.
    final startedMarker = smokeMarkerFile;
    if (startedMarker != null && startedMarker.isNotEmpty) {
      try {
        File('$startedMarker.started').writeAsStringSync(
          'TONGCUT_SMOKE_STARTED source=$smokeSource '
          'envSmoke=${Platform.environment['TONGCUT_HEADLESS_SMOKE']} '
          'envMarker=${Platform.environment['TONGCUT_SMOKE_MARKER_FILE']}\n',
        );
      } on Object {
        // Diagnostics must never break startup.
      }
    }
    var firstFrameDrawn = false;
    Timer(const Duration(seconds: 50), () {
      if (!firstFrameDrawn) {
        stderr.writeln(
          'TONGCUT_SMOKE_TIMEOUT: no first frame within 50s',
        );
        final timeoutMarker = smokeMarkerFile;
        if (timeoutMarker != null && timeoutMarker.isNotEmpty) {
          try {
            File('$timeoutMarker.timeout')
                .writeAsStringSync('TONGCUT_SMOKE_TIMEOUT\n');
          } on Object {
            // Diagnostic only.
          }
        }
        exit(3);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      firstFrameDrawn = true;
      await Future<void>.delayed(const Duration(milliseconds: 750));
      // Marker file first, synchronously: a stalled stdout
      // flush (GUI subsystem / dead channel) must not lose the
      // launch proof or block the exit.
      final markerFile = smokeMarkerFile;
      if (markerFile != null && markerFile.isNotEmpty) {
        try {
          File(markerFile).writeAsStringSync('TONGCUT_SMOKE_READY\n');
        } on Object {
          // Marker write failure must not mask the launch proof:
          // CI also checks the exit code / stdout where available,
          // and a missing marker file fails the CI step honestly.
        }
      }
      // Backstop: exit even if stdout.flush() stalls.
      Timer(const Duration(seconds: 5), () => exit(0));
      stdout.writeln('TONGCUT_SMOKE_READY');
      await stdout.flush();
      exit(0);
    });
  }
  AppLocaleController controller;
  AppSettingsController? settingsController;
  CrashReportStore? crashStore;
  try {
    // A settings root that cannot be located must not block
    // startup (see above) -- including one that never answers:
    // bound the wait, then fall back to session-only settings.
    final settingsFile = await resolveLocaleSettingsFile().timeout(
      const Duration(seconds: 10),
    );
    settingsController = AppSettingsController(
      initial: AppSettingsController.readSaved(settingsFile),
      settingsFile: settingsFile,
    );
    // Slice 14 opt-in crash capture: local log beside the
    // settings file (app-support on mobile). Consent comes from
    // the saved setting (OFF by default); if the settings root
    // cannot be resolved, capture stays off — consent unknown
    // means no capture, never a temp-folder fallback.
    crashStore = CrashReportStore(
      Directory('${settingsFile.parent.path}/crash-reports'),
      enabled: settingsController.settings.crashReporting,
    );
    installCrashCapture(crashStore);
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
  runWithCrashCapture(crashStore, () {
    runApp(
      TongCutApp(
        localeController: controller,
        settingsController: settingsController,
        crashStore: crashStore,
      ),
    );
  });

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
  const TongCutApp({
    super.key,
    this.localeController,
    this.settingsController,
    this.crashStore,
    this.home,
  });

  /// Injectable for tests; defaults to an English session
  /// controller so isolated pumps never touch the filesystem.
  final AppLocaleController? localeController;

  /// Injectable for tests; defaults to session-only defaults.
  final AppSettingsController? settingsController;

  /// Opt-in crash-report store (slice 14); null disables the
  /// next-launch notice and Settings crash controls.
  final CrashReportStore? crashStore;

  /// Injectable home for tests/screenshots; defaults to [HomeScreen].
  final Widget? home;

  @override
  State<TongCutApp> createState() => _TongCutAppState();
}

class _TongCutAppState extends State<TongCutApp> {
  late final AppLocaleController _localeController;
  late final AppSettingsController _settingsController;
  late final bool _ownsController;
  late final bool _ownsSettings;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.localeController == null;
    _localeController = widget.localeController ?? AppLocaleController();
    _ownsSettings = widget.settingsController == null;
    _settingsController = widget.settingsController ?? AppSettingsController();
    _syncCrashConsent();
    _settingsController.addListener(_syncCrashConsent);
  }

  /// The Settings toggle is the consent gate for capture.
  void _syncCrashConsent() {
    widget.crashStore?.enabled = _settingsController.settings.crashReporting;
  }

  @override
  void dispose() {
    _settingsController.removeListener(_syncCrashConsent);
    if (_ownsController) _localeController.dispose();
    if (_ownsSettings) _settingsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_localeController, _settingsController]),
      builder: (context, _) {
        final locale = _localeController.locale;
        return TongCutLocaleScope(
          controller: _localeController,
          child: TongCutSettingsScope(
            controller: _settingsController,
            child: MaterialApp(
              title: 'TongCut',
              debugShowCheckedModeBanner: false,
              theme: tongCutTheme(
                fontFamily: fontFamilyForLocale(locale),
                fontFamilyFallback: fontFallbackForLocale(locale),
              ),
              locale: _localeController.flutterLocale,
              supportedLocales: [
                for (final candidate in TongLocale.values)
                  Locale(candidate.code),
              ],
              // material_ui's delegates cover Material + Cupertino +
              // Widgets and support pa/hi (the framework Cupertino
              // delegate does not support Punjabi).
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              builder: (context, child) {
                final styled = DefaultTextStyle.merge(
                  style: TextStyle(
                    fontFamily: fontFamilyForLocale(locale),
                    fontFamilyFallback: fontFallbackForLocale(locale),
                  ),
                  child: child ?? const SizedBox.shrink(),
                );
                // Accessibility setting: respect the OS large-text
                // scale (default), or pin to 1.0 at the user's
                // explicit choice in Settings.
                if (_settingsController.settings.respectLargeText) {
                  return styled;
                }
                return MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.noScaling),
                  child: styled,
                );
              },
              home:
                  widget.home ??
                  Column(
                    children: [
                      if (widget.crashStore != null)
                        SafeArea(
                          bottom: false,
                          child: CrashNoticeBanner(store: widget.crashStore!),
                        ),
                      Expanded(
                        child: HomeScreen(crashStore: widget.crashStore),
                      ),
                    ],
                  ),
            ),
          ),
        );
      },
    );
  }
}
