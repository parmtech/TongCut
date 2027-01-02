import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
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

/// Build identifier stamped into every report so a shared report
/// can be matched to the exact symbol archive (dSYM / ELF symbols /
/// Dart snapshot) for offline symbolication. CI/release builds set
/// `--dart-define=TONGCUT_BUILD_ID=<commit-or-build>`; without it
/// the id is version+ABI, which groups correctly but cannot pick
/// between two builds of the same version (stated in docs).
const String kCrashBuildIdDefine = String.fromEnvironment('TONGCUT_BUILD_ID');

String crashBuildId({String appVersion = kTongCutVersion}) =>
    kCrashBuildIdDefine.isNotEmpty
    ? kCrashBuildIdDefine
    : 'tongcut-$appVersion-${Abi.current()}';

/// One symbolication-ready stack frame. Native frames carry
/// [module] + [offset] (PC relative to the module load base, so
/// ASLR does not defeat offline symbolication against the matching
/// [CrashReport.buildId] symbol archive); Dart frames carry the
/// function [symbol] + `package:` [location]. Fields are redacted
/// before storage like the rest of the report.
class CrashFrame {
  const CrashFrame({this.module, this.offset, this.symbol, this.location});

  final String? module;

  /// Hex offset within [module], e.g. `0x1a2b3c`.
  final String? offset;
  final String? symbol;
  final String? location;

  /// Grouping signature: symbol when known, else module+offset,
  /// else location without line/column (lines move between builds;
  /// the exact location stays in the stored frame).
  String get signature {
    if (symbol != null && symbol!.isNotEmpty) return 'fn:$symbol';
    if (module != null) return 'mod:$module+${offset ?? '?'}';
    if (location != null) {
      return 'loc:${location!.replaceAll(RegExp(r':\d+(:\d+)?$'), '')}';
    }
    return 'unknown';
  }

  Map<String, Object?> toJson() => {
    if (module != null) 'module': module,
    if (offset != null) 'offset': offset,
    if (symbol != null) 'symbol': symbol,
    if (location != null) 'location': location,
  };

  static CrashFrame? fromJson(Object? value) {
    if (value is! Map) return null;
    String? field(String key) {
      final v = value[key];
      return v is String && v.isNotEmpty ? v : null;
    }

    final frame = CrashFrame(
      module: field('module'),
      offset: field('offset'),
      symbol: field('symbol'),
      location: field('location'),
    );
    return frame.signature == 'unknown' ? null : frame;
  }

  @override
  String toString() {
    if (module != null) {
      return '$module+${offset ?? '?'}'
          '${symbol != null ? ' ($symbol)' : ''}';
    }
    if (symbol != null) {
      return '$symbol${location != null ? ' ($location)' : ''}';
    }
    return location ?? '(unknown frame)';
  }
}

final RegExp _nativeFrameLine = RegExp(
  r'^frame=(?:0x[0-9a-fA-F]+\s+)?([^\s+]+)\+(0x[0-9a-fA-F]+)(?:\s+\(([^)]*)\))?$',
);
final RegExp _dartFrameLine = RegExp(r'^#\d+\s+(.+?)\s+\(([^)]+)\)$');
final RegExp _appleFrameLine = RegExp(
  r'^\d+\s+(\S+)\s+0x[0-9a-fA-F]+\s+(.+?)\s+\+\s+(\d+)$',
);
final RegExp _javaFrameLine = RegExp(r'^([\w.$]+)\.([\w$<>]+)\(([^)]*)\)$');

/// Parses symbolication-ready frames out of a (redacted) stack /
/// native detail text. Recognises, in order: the native raw
/// contract `frame=<module>+0x<offset> [(symbol)]` written by the
/// platform handlers, Dart `#n fn (package:...)` frames, Apple
/// `n Module 0xADDR symbol + offset` call-stack lines, and Java
/// `pkg.Class.method(File.java:line)` frames. Bounded to
/// [maxFrames]; unrecognised lines are skipped, never guessed.
List<CrashFrame> parseCrashFrames(String stack, {int maxFrames = 32}) {
  final frames = <CrashFrame>[];
  for (final rawLine in stack.split('\n')) {
    if (frames.length >= maxFrames) break;
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    var match = _nativeFrameLine.firstMatch(line);
    if (match != null) {
      frames.add(
        CrashFrame(
          module: match.group(1),
          offset: match.group(2)!.toLowerCase(),
          symbol: match.group(3),
        ),
      );
      continue;
    }
    match = _dartFrameLine.firstMatch(line);
    if (match != null) {
      frames.add(
        CrashFrame(symbol: match.group(1)!.trim(), location: match.group(2)),
      );
      continue;
    }
    match = _appleFrameLine.firstMatch(line);
    if (match != null) {
      final offset = int.tryParse(match.group(3)!);
      frames.add(
        CrashFrame(
          module: match.group(1),
          offset: offset == null ? null : '0x${offset.toRadixString(16)}',
          symbol: match.group(2)!.trim(),
        ),
      );
      continue;
    }
    match = _javaFrameLine.firstMatch(line);
    if (match != null) {
      frames.add(
        CrashFrame(
          symbol: '${match.group(1)}.${match.group(2)}',
          location: match.group(3),
        ),
      );
    }
  }
  return frames;
}

/// Normalises an error line for grouping: hex addresses, long
/// digit runs (ids, timestamps, sizes) and whitespace collapse, so
/// the same crash with different addresses/ids groups together.
/// Short numbers are kept (`e0` vs `e1` stay distinct crashes).
String normalizeCrashError(String error) {
  var out = error.toLowerCase();
  out = out.replaceAll(RegExp(r'0x[0-9a-f]+'), '0x…');
  out = out.replaceAll(RegExp(r'\b\d{6,}\b'), '…');
  out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
  return out;
}

/// Deterministic local grouping fingerprint (slice K, 9.4):
/// FNV-1a over the normalised error + the top frame signatures.
/// Two 32-bit lanes with different seeds give a stable 16-hex id
/// with no crypto dependency; this is a grouping key, not a
/// security hash. Source hook, timestamp, OS and app version are
/// deliberately excluded so the same crash captured via different
/// hooks (or after an update that did not move the top frames)
/// still groups; [CrashReport.buildId] carries the exact build.
String crashFingerprint({
  required String error,
  required List<CrashFrame> frames,
}) {
  final input = StringBuffer(normalizeCrashError(error));
  for (final frame in frames.take(5)) {
    input
      ..write('\n')
      ..write(frame.signature);
  }
  String lane(int seed) {
    var hash = seed;
    for (final unit in input.toString().codeUnits) {
      hash ^= unit & 0xff;
      hash = (hash * 0x01000193) & 0xffffffff;
      hash ^= (unit >> 8) & 0xff;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  return '${lane(0x811c9dc5)}${lane(0x01000193 ^ 0x811c9dc5)}';
}

/// One deduplicated crash group: every stored report sharing a
/// fingerprint, with the total occurrence count (including
/// duplicates that were folded into the stored report instead of
/// writing a new file).
class CrashGroup {
  const CrashGroup({
    required this.fingerprint,
    required this.occurrences,
    required this.firstSeen,
    required this.lastSeen,
    required this.latest,
  });

  final String fingerprint;
  final int occurrences;
  final DateTime firstSeen;
  final DateTime lastSeen;
  final CrashReport latest;
}

/// One stored crash report. Format v2 (slice K) adds the local
/// grouping [fingerprint], symbolication-ready [frames] +
/// [buildId], and dedupe [occurrences]/[firstSeen]/[lastSeen];
/// v1 files still parse (fingerprint/frames are recomputed).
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
    this.fingerprint = '',
    this.buildId = '',
    this.abi = '',
    this.frames = const [],
    this.occurrences = 1,
    this.firstSeen,
    this.lastSeen,
    this.nativeKind,
    this.faultAddress,
  });

  final String id;
  final File file;

  /// First capture time (kept stable across deduped repeats).
  final DateTime timestamp;

  /// `flutter`, `platform`, `zone` or `native`.
  final String source;
  final String error;
  final String stack;
  final String appVersion;
  final String os;

  /// Local grouping key ([crashFingerprint]); '' only for a
  /// hand-built report that was never captured/parsed.
  final String fingerprint;

  /// Exact build for symbol-archive matching ([crashBuildId]).
  final String buildId;
  final String abi;
  final List<CrashFrame> frames;

  /// How many times this exact crash was captured, including
  /// repeats folded into this file by dedupe.
  final int occurrences;
  final DateTime? firstSeen;
  final DateTime? lastSeen;

  /// Native raw `kind=` value (e.g. `signal-11`, `seh-0xc0000005`)
  /// when [source] is `native`.
  final String? nativeKind;

  /// Faulting address as reported by the native handler, when it
  /// captured one. The symbolication input is the frame
  /// module+offset; this is diagnostic context only.
  final String? faultAddress;

  CrashReport copyWith({int? occurrences, DateTime? lastSeen, String? stack}) =>
      CrashReport(
        id: id,
        file: file,
        timestamp: timestamp,
        source: source,
        error: error,
        stack: stack ?? this.stack,
        appVersion: appVersion,
        os: os,
        fingerprint: fingerprint,
        buildId: buildId,
        abi: abi,
        frames: frames,
        occurrences: occurrences ?? this.occurrences,
        firstSeen: firstSeen,
        lastSeen: lastSeen ?? this.lastSeen,
        nativeKind: nativeKind,
        faultAddress: faultAddress,
      );

  Map<String, Object?> toJson() => {
    'format': 'tongcut-crash-report',
    'version': 2,
    'id': id,
    'timestamp': timestamp.toUtc().toIso8601String(),
    'source': source,
    'appVersion': appVersion,
    'buildId': buildId,
    'abi': abi,
    'os': os,
    'fingerprint': fingerprint,
    'occurrences': occurrences,
    'firstSeen': (firstSeen ?? timestamp).toUtc().toIso8601String(),
    'lastSeen': (lastSeen ?? timestamp).toUtc().toIso8601String(),
    if (nativeKind != null) 'nativeKind': nativeKind,
    if (faultAddress != null) 'faultAddress': faultAddress,
    'frames': [for (final frame in frames) frame.toJson()],
    'error': error,
    'stack': stack,
    'note':
        'Captured locally with the user\'s opt-in consent. Paths and '
        'media names are redacted. TongCut never uploads this file; '
        'it is shared only by explicit user action. Grouping is '
        'local (fingerprint); symbolicate frames (module+offset) '
        'against the symbol archive matching buildId.',
  };

  /// Human-readable form shown in-app and shared as `.txt`.
  String get text =>
      'TongCut crash report\n'
      'Time: ${timestamp.toUtc().toIso8601String()}\n'
      'App: $appVersion\n'
      'Build: $buildId\n'
      'OS: $os\n'
      'Source: $source\n'
      'Group: $fingerprint (seen $occurrences '
      '${occurrences == 1 ? 'time' : 'times'}, '
      'first ${(firstSeen ?? timestamp).toUtc().toIso8601String()}, '
      'last ${(lastSeen ?? timestamp).toUtc().toIso8601String()})\n'
      '${nativeKind != null ? 'Native kind: $nativeKind\n' : ''}'
      '${faultAddress != null ? 'Fault address: $faultAddress\n' : ''}'
      '${frames.isEmpty ? '' : '\nFrames (symbolication-ready):\n${frames.map((f) => '  $f').join('\n')}\n'}'
      '\nError:\n$error\n'
      '\nStack:\n$stack\n';

  static CrashReport? tryParse(File file) {
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final error = '${decoded['error'] ?? ''}';
      final stack = '${decoded['stack'] ?? ''}';
      final storedFrames = decoded['frames'];
      final frames = storedFrames is List
          ? [for (final value in storedFrames) ?CrashFrame.fromJson(value)]
          : parseCrashFrames(stack);
      final timestamp =
          DateTime.tryParse('${decoded['timestamp']}') ??
          file.lastModifiedSync();
      final occurrences = decoded['occurrences'];
      return CrashReport(
        id: '${decoded['id'] ?? file.uri.pathSegments.last}',
        file: file,
        timestamp: timestamp,
        source: '${decoded['source'] ?? 'unknown'}',
        error: error,
        stack: stack,
        appVersion: '${decoded['appVersion'] ?? ''}',
        os: '${decoded['os'] ?? ''}',
        // v1 files have no fingerprint: recompute so old reports
        // group/dedupe with new captures of the same crash.
        fingerprint:
            decoded['fingerprint'] is String &&
                (decoded['fingerprint'] as String).isNotEmpty
            ? decoded['fingerprint'] as String
            : crashFingerprint(error: error, frames: frames),
        buildId: '${decoded['buildId'] ?? ''}',
        abi: '${decoded['abi'] ?? ''}',
        frames: frames,
        occurrences: occurrences is int && occurrences > 0 ? occurrences : 1,
        firstSeen: DateTime.tryParse('${decoded['firstSeen']}') ?? timestamp,
        lastSeen: DateTime.tryParse('${decoded['lastSeen']}') ?? timestamp,
        nativeKind: decoded['nativeKind'] is String
            ? decoded['nativeKind'] as String
            : null,
        faultAddress: decoded['faultAddress'] is String
            ? decoded['faultAddress'] as String
            : null,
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

  /// Total captured crashes including deduped repeats.
  int get totalOccurrences =>
      reports().fold(0, (sum, report) => sum + report.occurrences);

  /// Stored reports grouped by fingerprint, most recently seen
  /// group first. This is the whole grouping backend: local,
  /// deterministic, no upload (docs/CRASH_REPORTING.md).
  List<CrashGroup> groups() {
    final byFingerprint = <String, List<CrashReport>>{};
    for (final report in reports()) {
      byFingerprint.putIfAbsent(report.fingerprint, () => []).add(report);
    }
    final groups = [
      for (final entry in byFingerprint.entries)
        CrashGroup(
          fingerprint: entry.key,
          occurrences: entry.value.fold(
            0,
            (sum, report) => sum + report.occurrences,
          ),
          firstSeen: entry.value
              .map((r) => r.firstSeen ?? r.timestamp)
              .reduce((a, b) => a.isBefore(b) ? a : b),
          lastSeen: entry.value
              .map((r) => r.lastSeen ?? r.timestamp)
              .reduce((a, b) => a.isAfter(b) ? a : b),
          latest: entry.value.reduce(
            (a, b) =>
                (a.lastSeen ?? a.timestamp).isAfter(b.lastSeen ?? b.timestamp)
                ? a
                : b,
          ),
        ),
    ]..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    return groups;
  }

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
  ///
  /// Dedupe (slice K): a repeat of an already-stored fingerprint
  /// does not write a new file — it increments that report's
  /// [CrashReport.occurrences], refreshes lastSeen, re-arms the
  /// pending notice, and returns the updated report. The bounded
  /// count therefore bounds distinct crashes, not repeats.
  CrashReport? capture(
    Object error,
    StackTrace? stack, {
    required String source,
    List<CrashFrame>? frames,
    String? nativeKind,
    String? faultAddress,
  }) {
    if (!_enabled) return null;
    try {
      final now = _clock().toUtc();
      final errorText = _truncate(
        redactCrashText('${error.runtimeType}: $error'),
        _kErrorMaxChars,
      );
      final stackText = _truncate(
        redactCrashText(stack?.toString() ?? '(no stack trace)'),
        _kStackMaxChars,
      );
      final parsedFrames = [
        for (final frame in frames ?? parseCrashFrames(stackText))
          CrashFrame(
            module: frame.module == null
                ? null
                : redactCrashText(frame.module!),
            offset: frame.offset,
            symbol: frame.symbol == null
                ? null
                : redactCrashText(frame.symbol!),
            location: frame.location == null
                ? null
                : redactCrashText(frame.location!),
          ),
      ];
      final fingerprint = crashFingerprint(
        error: errorText,
        frames: parsedFrames,
      );
      directory.createSync(recursive: true);
      // Dedupe: fold a repeat into the stored report.
      for (final existing in reports()) {
        if (existing.fingerprint != fingerprint) continue;
        final updated = existing.copyWith(
          occurrences: existing.occurrences + 1,
          lastSeen: now,
        );
        _writeReport(updated);
        _pendingFile.writeAsStringSync(updated.id, flush: true);
        notifyListeners();
        return updated;
      }
      final id = 'crash-${now.microsecondsSinceEpoch}-${_sequence++}';
      final report = CrashReport(
        id: id,
        file: File('${directory.path}/$id.json'),
        timestamp: now,
        source: source,
        error: errorText,
        stack: stackText,
        appVersion: kTongCutVersion,
        os: redactCrashText(_osDescription),
        fingerprint: fingerprint,
        buildId: crashBuildId(),
        abi: '${Abi.current()}',
        frames: parsedFrames,
        firstSeen: now,
        lastSeen: now,
        nativeKind: nativeKind,
        faultAddress: faultAddress,
      );
      _writeReport(report);
      _pendingFile.writeAsStringSync(id, flush: true);
      _rotate();
      notifyListeners();
      return report;
    } on Object {
      // Fail-safe: capture must never crash the app itself.
      return null;
    }
  }

  /// Bounded atomic write (temp + rename), hard-trimming the stack
  /// tail if the encoded report would exceed the byte bound.
  void _writeReport(CrashReport report) {
    var encoded = const JsonEncoder.withIndent('  ').convert(report.toJson());
    if (encoded.length > kCrashReportMaxBytes) {
      final trimmed = report.copyWith(stack: _truncate(report.stack, 4000));
      encoded = const JsonEncoder.withIndent('  ').convert(trimmed.toJson());
    }
    final temp = File('${report.file.path}.tmp');
    temp.writeAsStringSync(encoded, flush: true);
    temp.renameSync(report.file.path);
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
        final groups = store.groups();
        return MaterialBanner(
          key: const Key('crash-notice-banner'),
          leading: const Icon(Icons.bug_report_outlined),
          content: Text(
            '${context.t('TongCut hit a problem last time and saved a crash report on this device. Nothing was uploaded. You can view it, share it, or delete it.')}'
            '${groups.isEmpty ? '' : '\n${context.t('Distinct crashes: {0} (seen {1} times in total).', [groups.length, store.totalOccurrences])}'}',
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
