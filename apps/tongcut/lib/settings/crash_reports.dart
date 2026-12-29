import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_locale.dart';
import '../share/share_sheet.dart';
import 'app_settings.dart';

/// Opt-in crash reporting (slice 14, blueprint 9.4).
///
/// Consent model, stated plainly because there is no server:
/// - OFF by default (`AppSettings.crashReporting`). While off,
///   nothing is captured and no report file is written.
/// - While on, uncaught errors (Flutter framework, platform
///   dispatcher, root zone) are written to a bounded local log in
///   app-support storage (`<settings dir>/crash-reports/`).
/// - There is NO upload endpoint and NO network code here. A
///   report leaves the device only when the user explicitly taps
///   Share in Settings / the next-launch notice and picks a
///   destination in the OS share sheet.
/// - Reports are redacted before writing: user home/app paths,
///   media file paths and names, and email addresses never land
///   in the file. No project content, clip names or media bytes
///   are included — only error type/message (redacted), stack
///   (redacted), app version, OS name/version and timestamp.
/// - Capture is fail-safe: any failure inside capture is
///   swallowed; capturing must never crash the app itself.
const int kCrashReportMaxCount = 10;
const int kCrashReportMaxBytes = 32 * 1024;
const int _kErrorMaxChars = 2000;
const int _kStackMaxChars = 16000;

/// Redacts personal paths/names from [text] for a crash report.
///
/// Order matters: whole paths first (so a media name inside a
/// path cannot survive), then bare media filenames, then emails.
/// Stack frames keep `package:` URIs and function names — those
/// are TongCut code locations, not user data.
String redactCrashText(String text) {
  var out = text;
  // Windows paths: C:\Users\name\... and UNC \\host\share\...
  out = out.replaceAll(
    RegExp(
      r'[A-Za-z]:\\[^\s"'
      "'"
      r'<>|]+',
    ),
    '<path>',
  );
  out = out.replaceAll(
    RegExp(
      r'\\\\[^\s"'
      "'"
      r'<>|]+',
    ),
    '<path>',
  );
  // file:// URIs.
  out = out.replaceAll(
    RegExp(
      r'file://[^\s"'
      "'"
      r'<>]+',
    ),
    '<path>',
  );
  // POSIX absolute paths with at least two segments (home, app
  // support, storage, temp). Single-segment /name is left alone
  // only when it is not a media filename (handled below).
  out = out.replaceAll(
    RegExp(
      r'/(?:[^\s/"'
      "'"
      r'<>]+/)+[^\s"'
      "'"
      r'<>]*',
    ),
    '<path>',
  );
  // Bare media/project filenames anywhere (quoted or not).
  out = out.replaceAll(
    RegExp(
      r'[^\s/"'
      "'"
      r'<>]+\.(?:mp4|mov|mkv|webm|avi|m4v|mp3|wav|m4a|aac|flac|ogg|'
      r'jpg|jpeg|png|gif|webp|heic|heif|bmp|tif|tiff|tongcut|srt|vtt|'
      r'cube|json)\b',
      caseSensitive: false,
    ),
    '<file>',
  );
  // Email addresses.
  out = out.replaceAll(
    RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'),
    '<email>',
  );
  return out;
}

String _truncate(String text, int maxChars) =>
    text.length <= maxChars ? text : '${text.substring(0, maxChars)}…';

/// One stored crash report.
class CrashReport {
  const CrashReport({
    required this.id,
    required this.file,
    required this.timestamp,
    required this.source,
    required this.error,
    required this.stack,
    required this.appVersion,
    required this.os,
  });

  final String id;
  final File file;
  final DateTime timestamp;

  /// `flutter`, `platform` or `zone`.
  final String source;
  final String error;
  final String stack;
  final String appVersion;
  final String os;

  Map<String, Object?> toJson() => {
    'format': 'tongcut-crash-report',
    'version': 1,
    'id': id,
    'timestamp': timestamp.toUtc().toIso8601String(),
    'source': source,
    'appVersion': appVersion,
    'os': os,
    'error': error,
    'stack': stack,
    'note':
        'Captured locally with the user\'s opt-in consent. Paths and '
        'media names are redacted. TongCut never uploads this file; '
        'it is shared only by explicit user action.',
  };

  /// Human-readable form shown in-app and shared as `.txt`.
  String get text =>
      'TongCut crash report\n'
      'Time: ${timestamp.toUtc().toIso8601String()}\n'
      'App: $appVersion\n'
      'OS: $os\n'
      'Source: $source\n'
      '\nError:\n$error\n'
      '\nStack:\n$stack\n';

  static CrashReport? tryParse(File file) {
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      return CrashReport(
        id: '${decoded['id'] ?? file.uri.pathSegments.last}',
        file: file,
        timestamp:
            DateTime.tryParse('${decoded['timestamp']}') ??
            file.lastModifiedSync(),
        source: '${decoded['source'] ?? 'unknown'}',
        error: '${decoded['error'] ?? ''}',
        stack: '${decoded['stack'] ?? ''}',
        appVersion: '${decoded['appVersion'] ?? ''}',
        os: '${decoded['os'] ?? ''}',
      );
    } on Object {
      return null;
    }
  }
}

/// Bounded local crash-report log. All methods are fail-safe:
/// IO errors are swallowed (capture/list/delete never throw into
/// the app), except where a caller explicitly needs the result.
class CrashReportStore extends ChangeNotifier {
  CrashReportStore(
    this.directory, {
    this._enabled = false,
    DateTime Function()? clock,
    String? osDescription,
  }) : _clock = clock ?? DateTime.now,
       _osDescription =
           osDescription ??
           '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';

  final Directory directory;
  final DateTime Function() _clock;
  final String _osDescription;
  bool _enabled;
  int _sequence = 0;

  /// Consent gate. Synced from `AppSettings.crashReporting` by
  /// the app shell; while false [capture] writes nothing.
  bool get enabled => _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    notifyListeners();
  }

  File get _pendingFile => File('${directory.path}/.pending-notice');

  List<File> _reportFiles() {
    try {
      if (!directory.existsSync()) return const [];
      final files =
          directory
              .listSync(followLinks: false)
              .whereType<File>()
              .where(
                (f) =>
                    f.uri.pathSegments.last.startsWith('crash-') &&
                    f.path.endsWith('.json'),
              )
              .toList()
            ..sort((a, b) => b.path.compareTo(a.path));
      return files;
    } on Object {
      return const [];
    }
  }

  /// Stored reports, newest first. Corrupt files are skipped.
  List<CrashReport> reports() => [
    for (final file in _reportFiles()) ?CrashReport.tryParse(file),
  ];

  CrashReport? get latest {
    final all = reports();
    return all.isEmpty ? null : all.first;
  }

  int get count => _reportFiles().length;

  /// True when a crash was captured since the notice was last
  /// dismissed/deleted — drives the next-launch notice.
  bool get hasPendingNotice {
    try {
      return _pendingFile.existsSync() && count > 0;
    } on Object {
      return false;
    }
  }

  /// Captures one error if consent is on. Returns the report, or
  /// null when off / on any internal failure. Never throws.
  CrashReport? capture(
    Object error,
    StackTrace? stack, {
    required String source,
  }) {
    if (!_enabled) return null;
    try {
      final now = _clock().toUtc();
      final id = 'crash-${now.microsecondsSinceEpoch}-${_sequence++}';
      final report = CrashReport(
        id: id,
        file: File('${directory.path}/$id.json'),
        timestamp: now,
        source: source,
        error: _truncate(
          redactCrashText('${error.runtimeType}: $error'),
          _kErrorMaxChars,
        ),
        stack: _truncate(
          redactCrashText(stack?.toString() ?? '(no stack trace)'),
          _kStackMaxChars,
        ),
        appVersion: kTongCutVersion,
        os: redactCrashText(_osDescription),
      );
      var encoded = const JsonEncoder.withIndent('  ').convert(report.toJson());
      if (encoded.length > kCrashReportMaxBytes) {
        // Hard bound even if redaction/truncation estimates miss:
        // drop the stack tail rather than write an unbounded file.
        final trimmed = CrashReport(
          id: report.id,
          file: report.file,
          timestamp: report.timestamp,
          source: report.source,
          error: report.error,
          stack: _truncate(report.stack, 4000),
          appVersion: report.appVersion,
          os: report.os,
        );
        encoded = const JsonEncoder.withIndent('  ').convert(trimmed.toJson());
      }
      directory.createSync(recursive: true);
      final temp = File('${report.file.path}.tmp');
      temp.writeAsStringSync(encoded, flush: true);
      temp.renameSync(report.file.path);
      _pendingFile.writeAsStringSync(id, flush: true);
      _rotate();
      notifyListeners();
      return report;
    } on Object {
      // Fail-safe: capture must never crash the app itself.
      return null;
    }
  }

  void _rotate() {
    try {
      final files = _reportFiles();
      for (final file in files.skip(kCrashReportMaxCount)) {
        try {
          file.deleteSync();
        } on Object {
          // Locked/vanished: leave it; count bound retries next time.
        }
      }
    } on Object {
      // Rotation is best-effort.
    }
  }

  /// Dismisses the next-launch notice; reports are kept.
  void dismissPendingNotice() {
    try {
      if (_pendingFile.existsSync()) _pendingFile.deleteSync();
    } on Object {
      // Best-effort.
    }
    notifyListeners();
  }

  /// Deletes every stored report and the pending marker.
  /// Returns how many report files were deleted.
  int deleteAll() {
    var deleted = 0;
    for (final file in _reportFiles()) {
      try {
        file.deleteSync();
        deleted++;
      } on Object {
        // Skip locked files; caller recounts via [count].
      }
    }
    dismissPendingNotice();
    notifyListeners();
    return deleted;
  }

  /// Writes [report] as a shareable `.txt` beside the log and
  /// returns it. Only ever called from an explicit Share tap.
  File? exportTextFile(CrashReport report) {
    try {
      directory.createSync(recursive: true);
      final file = File('${directory.path}/${report.id}.txt');
      file.writeAsStringSync(report.text, flush: true);
      return file;
    } on Object {
      return null;
    }
  }
}

/// Installs the three capture hooks. Previous handlers are
/// chained (framework errors still present as before); the
/// platform handler returns true only when consent captured the
/// error, otherwise the previous handler / default decides.
/// Returns a restore function (tests).
void Function() installCrashCapture(CrashReportStore store) {
  final previousFlutter = FlutterError.onError;
  final previousPlatform = PlatformDispatcher.instance.onError;
  FlutterError.onError = (details) {
    store.capture(details.exception, details.stack, source: 'flutter');
    if (previousFlutter != null) {
      previousFlutter(details);
    } else {
      FlutterError.presentError(details);
    }
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    final captured = store.capture(error, stack, source: 'platform');
    if (captured != null) return true;
    return previousPlatform?.call(error, stack) ?? false;
  };
  return () {
    FlutterError.onError = previousFlutter;
    PlatformDispatcher.instance.onError = previousPlatform;
  };
}

/// Runs [body] in a guarded zone whose uncaught errors are
/// captured (when consent is on) instead of killing the app
/// silently. Capture failure never masks the original error path.
void runWithCrashCapture(CrashReportStore? store, void Function() body) {
  runZonedGuarded(body, (error, stack) {
    store?.capture(error, stack, source: 'zone');
  });
}

/// Next-launch notice: shown once after a captured crash until
/// dismissed or deleted. View / Share / Delete / Dismiss — Share
/// is the only way a report leaves the device, by explicit tap.
class CrashNoticeBanner extends StatelessWidget {
  const CrashNoticeBanner({super.key, required this.store, this.shareService});

  final CrashReportStore store;
  final ShareService? shareService;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        if (!store.hasPendingNotice) return const SizedBox.shrink();
        return MaterialBanner(
          key: const Key('crash-notice-banner'),
          leading: const Icon(Icons.bug_report_outlined),
          content: Text(
            context.t(
              'TongCut hit a problem last time and saved a crash report on this device. Nothing was uploaded. You can view it, share it, or delete it.',
            ),
          ),
          actions: [
            TextButton(
              key: const Key('crash-notice-view'),
              onPressed: () => showCrashReportDialog(
                context,
                store,
                shareService: shareService,
              ),
              child: Text(context.t('View report')),
            ),
            TextButton(
              key: const Key('crash-notice-delete'),
              onPressed: store.deleteAll,
              child: Text(context.t('Delete reports')),
            ),
            TextButton(
              key: const Key('crash-notice-dismiss'),
              onPressed: store.dismissPendingNotice,
              child: Text(context.t('Dismiss')),
            ),
          ],
        );
      },
    );
  }
}

/// Views the latest report with Share/Delete actions.
Future<void> showCrashReportDialog(
  BuildContext context,
  CrashReportStore store, {
  ShareService? shareService,
}) async {
  final report = store.latest;
  if (report == null) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('crash-report-dialog'),
      title: Text(context.t('Crash report')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: SelectableText(
            report.text,
            key: const Key('crash-report-text'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('crash-report-delete'),
          onPressed: () {
            store.deleteAll();
            Navigator.of(context).pop();
          },
          child: Text(context.t('Delete reports')),
        ),
        TextButton(
          key: const Key('crash-report-share'),
          onPressed: () async {
            final file = store.exportTextFile(report);
            if (file == null) return;
            final service = shareService ?? PlatformShareService();
            await service.shareFile(file.path, subject: 'TongCut crash report');
          },
          child: Text(context.t('Share report')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Close')),
        ),
      ],
    ),
  );
}
