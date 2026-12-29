import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import 'design/theme.dart';
import 'l10n/app_locale.dart';
import 'settings/app_settings.dart';
import 'settings/crash_reports.dart';
import 'screens/home_screen.dart';

/// Smoke-hook diagnostics (slice 15, PR #142 macOS exit 124).
///
/// The macOS runner smoke timed out (124) on both attempts with
/// only the Impeller line + "Communicating on a dead channel" in
/// the log: no watchdog line, no marker state. That could not
/// distinguish Dart main never running, first frame drawn but
/// exit() stalled in native teardown, or the marker path being
/// unwritable -- and the last is real on macOS: the Release
/// build is App-Sandboxed (Runner/Release.entitlements), so a
/// marker under /tmp is outside the container and the write is
/// denied. CI now points TONGCUT_SMOKE_MARKER_FILE inside the
/// app container, and each startup stage drops a synchronous
/// sidecar file next to it (<marker>.started / .runapp /
/// .timeout) so a failure annotation shows exactly how far
/// startup got. Sidecars are diagnostics only; the proof bar is
/// unchanged (first-frame marker + exit 0).
String? get _smokeMarkerPath {
  final markerFile = Platform.environment['TONGCUT_SMOKE_MARKER_FILE'];
  if (markerFile == null || markerFile.isEmpty) return null;
  return markerFile;
}

void _smokeWriteFile(String path, String contents) {
  // Create parent directories first: on a first launch the
  // sandbox container's tmp/ may not exist yet, and CI must NOT
  // pre-create ~/Library/Containers/<bundle-id> -- a hand-made
  // container directory (no containermanagerd metadata) can make
  // sandbox setup itself stall/deny before Dart main runs
  // (PR #142: exit 124 both attempts, no .started, no watchdog).
  // The sandboxed process creating dirs inside its own container
  // is always allowed.
  File(path).parent.createSync(recursive: true);
  File(path).writeAsStringSync(contents);
}

void _smokeWriteDiag(String suffix, String line) {
  stderr.writeln(line);
  final markerPath = _smokeMarkerPath;
  if (markerPath == null) return;
  try {
    _smokeWriteFile('$markerPath$suffix', '$line\n');
  } on Object {
    // Marker path unwritable (outside container / container not
    // yet created): fall back to the process temp directory,
    // which the sandbox always provides, so CI can still tell
    // how far startup got. Diagnostics only, never proof.
    try {
      _smokeWriteFile(
        '${Directory.systemTemp.path}/tongcut-smoke-marker.txt$suffix',
        '$line (fallback temp)\n',
      );
    } on Object {
      // Diagnostics must never break startup; CI reports a
      // missing sidecar honestly in the failure annotation.
    }
  }
}

/// Terminate the smoke process even if Dart/native teardown
/// stalls. dart:io exit() runs VM shutdown, which is exactly
/// what may hang on a dead platform channel; the C _exit (POSIX)
/// / ExitProcess (Windows) bypass teardown entirely. This is
/// smoke-only: normal launches never call it, and it can only
/// end a process whose proof marker is already written (exit 0)
/// or already failed (watchdog codes 3/4). FFI lookup failure
/// falls back to exit().
Never _smokeForceExit(int code) {
  try {
    if (Platform.isWindows) {
      final exitProcess = ffi.DynamicLibrary.open('kernel32.dll')
          .lookupFunction<ffi.Void Function(ffi.Uint32),
              void Function(int)>('ExitProcess');
      exitProcess(code);
    } else {
      final libcExit = ffi.DynamicLibrary.process().lookupFunction<
          ffi.Void Function(ffi.Int32), void Function(int)>('_exit');
      libcExit(code);
    }
  } on Object {
    // Fall through to dart:io exit below.
  }
  exit(code);
}

/// App entry: resolves the saved UI language (else the OS locale,
/// script-aware, else English) before first frame so the shell
/// never flashes the wrong language. A settings file that cannot
/// be located must not block startup — the switcher then works
/// session-only and says so when a save fails.
Future<void> main() async {
  // .started FIRST, before ensureInitialized (round 4): native
  // willFinish+didFinish fired on the macOS runner but no
  // .started appeared, so the stall is engine startup / Dart
  // isolate spawn / awakeFromNib -- or ensureInitialized itself.
  // Writing .started as the literal first statement removes the
  // last Dart-side ambiguity. Smoke only; normal launches skip.
  if (Platform.environment['TONGCUT_HEADLESS_SMOKE'] == '1') {
    _smokeWriteDiag('.started', 'TONGCUT_SMOKE_MAIN');
  }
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
  // await and runApp below. A 50s watchdog force-exits with a
  // stage-specific code (3 = no first frame, 4 = marker written
  // but exit stalled) and each stage drops a sidecar diagnostic
  // file -- see _smokeWriteDiag. The marker is still written
  // only after a real first frame; diagnostics and the watchdog
  // can only fail the proof, never fake it.
  final smoke = Platform.environment['TONGCUT_HEADLESS_SMOKE'] == '1';
  if (smoke) {
    // .started already written as main()'s first statement above.
    var firstFrameDrawn = false;
    var markerWritten = false;
    // Watchdog is NOT disarmed by the first frame: it is the
    // backstop for every stall, and its exit code says which.
    // 3 = no first frame in 50s; 4 = first frame + marker done
    // but the process was still alive at 50s (exit/teardown
    // stall). Force-exit bypasses the stalled teardown, so a
    // 124 from CI afterwards means even _exit never ran.
    Timer(const Duration(seconds: 50), () {
      if (!firstFrameDrawn) {
        _smokeWriteDiag(
          '.timeout',
          'TONGCUT_SMOKE_TIMEOUT: no first frame within 50s',
        );
        _smokeForceExit(3);
      } else {
        _smokeWriteDiag(
          '.timeout',
          'TONGCUT_SMOKE_EXIT_STALLED: first frame drawn '
              '(markerWritten=$markerWritten) but process '
              'still alive at 50s',
        );
        _smokeForceExit(4);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      firstFrameDrawn = true;
      await Future<void>.delayed(const Duration(milliseconds: 750));
      // Marker file first, synchronously: a stalled stdout
      // flush (GUI subsystem / dead channel) must not lose the
      // launch proof or block the exit.
      final markerPath = _smokeMarkerPath;
      if (markerPath != null) {
        try {
          _smokeWriteFile(markerPath, 'TONGCUT_SMOKE_READY\n');
          markerWritten = true;
        } on Object {
          // Marker write failure must not mask the launch proof:
          // CI also checks the exit code / stdout where available,
          // and a missing marker file fails the CI step honestly.
          // (On macOS this fires if the marker path is outside
          // the sandbox container -- CI must point it inside.)
          _smokeWriteDiag(
            '.marker-error',
            'TONGCUT_SMOKE_MARKER_WRITE_FAILED: $markerPath',
          );
          // Same first-frame proof, sandbox temp location: CI
          // accepts either path and labels which one it found.
          try {
            _smokeWriteFile(
              '${Directory.systemTemp.path}/tongcut-smoke-marker.txt',
              'TONGCUT_SMOKE_READY\n',
            );
            markerWritten = true;
          } on Object {
            // Both locations failed; CI annotation says so.
          }
        }
      } else {
        markerWritten = true;
      }
      // Backstop: force-exit even if stdout.flush() stalls.
      Timer(const Duration(seconds: 5), () => _smokeForceExit(0));
      stdout.writeln('TONGCUT_SMOKE_READY');
      try {
        await stdout.flush().timeout(const Duration(seconds: 2));
      } on Object {
        // Marker is already on disk; a dead stdout channel must
        // not block or fail the exit.
      }
      _smokeForceExit(0);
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
  if (smoke) {
    // Settings resolved (or fell back) and runApp was called:
    // if CI sees .started + .runapp but no marker, the stall is
    // between runApp and the first frame (engine/render), not
    // in Dart startup.
    _smokeWriteDiag('.runapp', 'TONGCUT_SMOKE_RUNAPP');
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
