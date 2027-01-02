import 'dart:io';

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import 'crash_reports.dart';

/// Native crash capture (slice C, blueprint 9.4).
///
/// Slice 14 captured Dart/Flutter errors only. This adds the native
/// layer under the same consent model: OFF by default, no upload
/// endpoint, local bounded log, share only by explicit user tap.
///
/// Protocol: when consent is on, Dart tells the platform runner
/// (channel [kNativeCrashChannel], method `install`) the crash-log
/// directory. The runner installs its handler:
/// - Android: `Thread.setDefaultUncaughtExceptionHandler`
///   (Kotlin/Java crashes) plus an NDK signal handler
///   (`libtongcut_crash.so`, slice K) for SIGSEGV/SIGABRT/SIGBUS/
///   SIGFPE/SIGILL in native code (FFmpeg/MediaPipe/engine).
/// - Linux/macOS/iOS: POSIX signal handlers (SIGSEGV/SIGABRT/
///   SIGBUS/SIGFPE/SIGILL) + NSUncaughtExceptionHandler on Apple.
/// - Windows: `SetUnhandledExceptionFilter` (SEH).
/// On a crash the handler writes one bounded raw file
/// `native-crash-<epoch>.txt` (`kind=...` first line, then detail;
/// slice K handlers also emit `signal=`, `fault=0x...` and
/// symbolication-ready `frame=<module>+0x<offset>` lines)
/// into that directory using only async-signal-safe / minimal
/// calls, then re-raises so the OS crash behaviour is unchanged.
/// On next launch [ingestNativeCrashFiles] redacts + bounds the
/// raw file through [CrashReportStore.capture] (source `native`)
/// and deletes the raw file. If consent is off at ingest, raw
/// files are deleted uncaptured. Nothing is ever uploaded.
const String kNativeCrashChannel = 'au.parmtech.tongcut/native_crash';

/// Raw native crash file prefix/suffix (runner contract).
const String kNativeCrashPrefix = 'native-crash-';
const String kNativeCrashSuffix = '.txt';

/// Max raw bytes read at ingest (handler writes far less).
const int kNativeCrashMaxRawBytes = 64 * 1024;

class NativeCrashBridge {
  NativeCrashBridge([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(kNativeCrashChannel);

  final MethodChannel _channel;

  /// Installs/removes the native handler. Returns true when the
  /// platform runner acknowledged; false (labelled by caller, never
  /// fatal) when no runner handler exists on this platform/build.
  Future<bool> install({
    required Directory directory,
    required bool enabled,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('install', {
        'directory': directory.path,
        'enabled': enabled,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on Object {
      return false;
    }
  }
}

/// Shared bridge.
final NativeCrashBridge sharedNativeCrashBridge = NativeCrashBridge();

/// Result of ingesting raw native crash files at launch.
class NativeCrashIngestResult {
  const NativeCrashIngestResult({
    required this.captured,
    required this.droppedNoConsent,
    required this.droppedUnreadable,
  });

  final int captured;
  final int droppedNoConsent;
  final int droppedUnreadable;
}

/// Ingests `native-crash-*.txt` files in the store directory.
/// Fail-safe: never throws into startup.
NativeCrashIngestResult ingestNativeCrashFiles(CrashReportStore store) {
  var captured = 0, noConsent = 0, unreadable = 0;
  try {
    final dir = store.directory;
    if (!dir.existsSync()) {
      return const NativeCrashIngestResult(
        captured: 0,
        droppedNoConsent: 0,
        droppedUnreadable: 0,
      );
    }
    final files = dir.listSync(followLinks: false).whereType<File>().where((f) {
      final name = f.uri.pathSegments.last;
      return name.startsWith(kNativeCrashPrefix) &&
          name.endsWith(kNativeCrashSuffix);
    }).toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      try {
        if (!store.enabled) {
          noConsent++;
        } else {
          final bytes = file.readAsBytesSync();
          final bounded = bytes.length > kNativeCrashMaxRawBytes
              ? bytes.sublist(0, kNativeCrashMaxRawBytes)
              : bytes;
          final text = String.fromCharCodes(
            bounded.where((b) => b == 10 || b == 13 || (b >= 32 && b < 127)),
          );
          final lines = text.split('\n');
          final kindLine = lines.isEmpty ? '' : lines.first.trim();
          final kind = kindLine.startsWith('kind=')
              ? kindLine.substring(5).trim()
              : 'unknown';
          final detail = lines.skip(1).join('\n').trim();
          // Slice K raw contract v2: fault=0x... plus
          // frame=<module>+0x<offset> lines become structured,
          // symbolication-ready frames on the stored report.
          String? faultAddress;
          for (final line in lines) {
            final trimmed = line.trim();
            if (trimmed.startsWith('fault=')) {
              faultAddress = trimmed.substring(6).trim();
            }
          }
          final report = store.capture(
            'Native crash ($kind)',
            StackTrace.fromString(
              detail.isEmpty ? '(no native detail captured)' : detail,
            ),
            source: 'native',
            frames: parseCrashFrames(detail),
            nativeKind: kind,
            faultAddress: faultAddress,
          );
          if (report != null) {
            captured++;
          } else {
            unreadable++;
          }
        }
      } on Object {
        unreadable++;
      } finally {
        // Raw file never survives ingest: it may contain unredacted
        // paths; the stored report is the redacted copy.
        try {
          file.deleteSync();
        } on Object {
          // Locked/vanished: next launch retries.
        }
      }
    }
  } on Object {
    // Startup must never fail because of crash-log housekeeping.
  }
  return NativeCrashIngestResult(
    captured: captured,
    droppedNoConsent: noConsent,
    droppedUnreadable: unreadable,
  );
}
