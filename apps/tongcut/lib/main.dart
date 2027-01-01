import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import 'design/theme.dart';
import 'editor/ios_media.dart';
import 'e2e/beauty_metrics_probe.dart';
import 'e2e/binary_e2e.dart';
import 'l10n/app_locale.dart';
import 'settings/app_settings.dart';
import 'settings/crash_reports.dart';
import 'settings/native_crash.dart';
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
  // iOS simulator (PR #142, rounds 2-3): the env vars never
  // armed this hook even though Dart main() demonstrably ran
  // (the settings await below called nativePaths, creating
  // Documents/imports+exports) and AppDelegate setenv()d them
  // before super. Round 3 evidence closed the loop: the native
  // process DID receive SIMCTL_CHILD_ env (.native sidecar:
  // smoke=1, marker set, both TONGCUT_ keys present) and the
  // scene activated (.active present), yet the config file
  // AppDelegate wrote to Documents/tongcut-smoke-config.txt sat
  // unconsumed and no .started appeared -- so Dart's
  // Platform.environment snapshot contains neither the TONGCUT_
  // vars nor a usable HOME, and round 2's $HOME/Documents
  // config read never even looked in the right place.
  //
  // Round 3 therefore arms from the one channel already proven
  // alive on this launch path: await nativePaths() here, early,
  // and read the config from the documentsDir it reports --
  // the same FileManager .documentDirectory AppDelegate writes
  // it to (IosMediaBridge.swift documentsDir()/nativePaths()).
  // No env, no HOME, no derived path. This is not an extra
  // channel call: startup already made exactly this call via
  // resolveLocaleSettingsFile -> resolveDraftsDirectory ->
  // draftsDir(); the bridge instance is now created here, its
  // nativePaths result memoized (ios_media.dart), and the same
  // instance passed down so draftsDir() reuses it. The await is
  // bounded (10s, the bound the settings await already had), so
  // a hung channel delays a normal launch no longer than it
  // already could; failure leaves the hook unarmed and settings
  // session-only, as before. $HOME/Documents remains only as a
  // fallback if the channel itself fails. Config read is still
  // synchronous and consume-once (deleted on read, so a later
  // normal launch is never armed by a stale file), and the
  // proof bar is unchanged: marker only after the first frame.
  final envSmoke = Platform.environment['TONGCUT_HEADLESS_SMOKE'] == '1';
  String? smokeMarkerFile = Platform.environment['TONGCUT_SMOKE_MARKER_FILE'];
  var smokeSource = envSmoke ? 'env' : 'none';
  IosNativeBridge? iosBridge;
  String? binaryE2eMarkerFile;
  IosNativePaths? iosPaths;
  String? smokeDocumentsDir;
  if (Platform.isIOS) {
    iosBridge = IosNativeBridge();
    try {
      iosPaths = await iosBridge.nativePaths().timeout(
        const Duration(seconds: 10),
      );
    } on Object {
      // Channel failed or hung: hook can still arm via the HOME
      // fallback below; settings fall back to session-only.
      iosPaths = null;
    }
    smokeDocumentsDir = iosPaths?.documentsDir;
    // Slice C (9.7): iOS binary-e2e arming via the same proven
    // config-file channel as the smoke hook (env never reaches
    // Dart on iOS simulator, PR #142). AppDelegate writes
    // tongcut-binary-e2e-config.txt from the
    // --tongcut-binary-e2e-marker=<path> launch argument;
    // consume-once here.
    if (smokeDocumentsDir != null) {
      final e2eConfig = File(
        '$smokeDocumentsDir/tongcut-binary-e2e-config.txt',
      );
      try {
        if (e2eConfig.existsSync()) {
          final marker = e2eConfig.readAsStringSync().trim();
          e2eConfig.deleteSync();
          if (marker.isNotEmpty) binaryE2eMarkerFile = marker;
        }
      } on Object {
        // Unreadable config: hook stays unarmed, CI fails on
        // the missing marker honestly.
      }
    }
    if (!envSmoke) {
      var viaHomeFallback = false;
      if (smokeDocumentsDir == null) {
        final home = Platform.environment['HOME'];
        if (home != null && home.isNotEmpty) {
          smokeDocumentsDir = '$home/Documents';
          viaHomeFallback = true;
        }
      }
      if (smokeDocumentsDir != null) {
        final config = File('$smokeDocumentsDir/tongcut-smoke-config.txt');
        try {
          if (config.existsSync()) {
            final path = config.readAsStringSync().trim();
            config.deleteSync();
            if (path.isNotEmpty) {
              smokeMarkerFile = path;
              smokeSource = viaHomeFallback ? 'config-home' : 'config';
            }
          }
        } on Object {
          // Unreadable config: hook stays unarmed and CI fails
          // honestly on the missing marker, as before.
        }
      }
    }
  }
  if (envSmoke || smokeSource.startsWith('config')) {
    // Diagnostic sidecar (never proof): proves Dart main()
    // reached the hook and names how it was armed.
    final startedMarker = smokeMarkerFile;
    if (startedMarker != null && startedMarker.isNotEmpty) {
      try {
        // Record what Dart actually saw (env snapshot, HOME) and
        // the documents path used, so a failure names its cause
        // instead of needing another round (PR #142 round 3).
        final dartTongcutKeys =
            Platform.environment.keys
                .where((key) => key.startsWith('TONGCUT_'))
                .toList()
              ..sort();
        File('$startedMarker.started').writeAsStringSync(
          'TONGCUT_SMOKE_STARTED source=$smokeSource '
          'envSmoke=${Platform.environment['TONGCUT_HEADLESS_SMOKE']} '
          'envMarker=${Platform.environment['TONGCUT_SMOKE_MARKER_FILE']} '
          'home=${Platform.environment['HOME']} '
          'documents=$smokeDocumentsDir '
          'dartTongcutKeys=${dartTongcutKeys.join(',')}\n',
        );
      } on Object {
        // Diagnostics must never break startup.
      }
    }
    var firstFrameDrawn = false;
    Timer(const Duration(seconds: 50), () {
      if (!firstFrameDrawn) {
        stderr.writeln('TONGCUT_SMOKE_TIMEOUT: no first frame within 50s');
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
    // On iOS the bridge from the smoke block above is passed
    // down so draftsDir() reuses its memoized nativePaths
    // result instead of a second channel call. If that call
    // already failed or timed out, do not wait on the same
    // channel again -- unless a TONGCUT_DRAFTS_DIR override is
    // set, which skips the channel entirely and must still run.
    if (Platform.isIOS &&
        iosPaths == null &&
        (Platform.environment['TONGCUT_DRAFTS_DIR'] ?? '').trim().isEmpty) {
      throw StateError('iOS native paths unavailable at startup');
    }
    final settingsFile = await resolveLocaleSettingsFile(bridge: iosBridge)
        .timeout(const Duration(seconds: 10));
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
    // Slice C (9.4): ingest any raw native crash file from a
    // previous run (redacted/bounded, consent-gated, raw deleted),
    // then arm the platform native handler if consent is on.
    // Fail-safe: neither step may block startup.
    ingestNativeCrashFiles(crashStore);
    sharedNativeCrashBridge.install(
      directory: crashStore.directory,
      enabled: crashStore.enabled,
    );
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
  // Slice C (9.7) app-binary edit/export e2e + beauty metrics
  // probe: CI launches the built binary with the env vars (or,
  // on iOS simulator, the launch-argument config above); after
  // the first frame the self-test runs and exits 0/1 with a
  // JSON marker. Unset in every normal launch.
  if (Platform.environment['TONGCUT_BEAUTY_METRICS_PROBE'] == '1') {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      exit(await runBeautyMetricsProbe());
    });
  }
  if (Platform.environment['TONGCUT_BINARY_E2E'] == '1' ||
      binaryE2eMarkerFile != null) {
    final markerOverride = binaryE2eMarkerFile;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      exit(await runBinaryE2eSelfTest(markerPathOverride: markerOverride));
    });
  }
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
    final store = widget.crashStore;
    if (store == null) return;
    store.enabled = _settingsController.settings.crashReporting;
    // Keep the native handler armed/disarmed with the same consent.
    sharedNativeCrashBridge.install(
      directory: store.directory,
      enabled: store.enabled,
    );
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
