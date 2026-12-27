import 'dart:io';

import 'package:flutter/services.dart';

/// Keeps a running export queue alive when the app leaves the
/// foreground (export-completion slice), per platform:
///
/// - Android: a foreground service with a progress notification
///   (`ExportForegroundService.kt`, dataSync type) — the export
///   continues with the app backgrounded/screen off.
/// - iOS: a `beginBackgroundTask` assertion — iOS grants a short
///   grace period (typically ~30s) to finish, NOT indefinite
///   background encoding; the label says so honestly.
/// - Desktop (Windows/macOS/Linux): no keeper needed — the
///   FFmpeg child process runs while the app is open, window
///   minimized or not. Closing the app ends exports.
///
/// Every call is best-effort: a missing/refused native keeper
/// never blocks or fails the export itself, it only means the
/// OS may suspend the app sooner. [label] states which guarantee
/// actually applies so the UI never overclaims. Real-device
/// background behaviour is NOT RUN (docs/EXPORT_QUEUE.md).
abstract class ExportBackgroundKeeper {
  /// Honest one-line description of the background guarantee.
  String get label;

  /// Queue became active: start keeping the process alive.
  Future<void> start(String title);

  /// Progress update (0..1 overall) for the notification.
  Future<void> update(double progress, String detail);

  /// Queue settled: release the keeper.
  Future<void> stop();
}

/// Platform keeper via the existing native_media channel
/// (Android foreground service / iOS background-task assertion;
/// desktop has no channel and needs none).
class PlatformExportBackgroundKeeper implements ExportBackgroundKeeper {
  PlatformExportBackgroundKeeper({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('au.parmtech.tongcut/native_media');

  final MethodChannel _channel;
  var _active = false;

  @override
  String get label {
    if (Platform.isAndroid) {
      return 'Background export: foreground service keeps '
          'exporting when the app is backgrounded.';
    }
    if (Platform.isIOS) {
      return 'Background export: iOS grants a short grace period '
          'to finish; long exports should stay in the app.';
    }
    return 'Background export: runs while TongCut is open '
        '(keep editing; closing the app ends exports).';
  }

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Older/native-less build: export still runs in-app.
    } on PlatformException {
      // Keeper refused (e.g. notification permission): the
      // export itself is unaffected; do not fail it.
    }
  }

  @override
  Future<void> start(String title) async {
    if (_active) return;
    _active = true;
    await _call('exportBackgroundStart', {'title': title});
  }

  @override
  Future<void> update(double progress, String detail) async {
    if (!_active) return;
    await _call('exportBackgroundUpdate', {
      'progress': progress.clamp(0.0, 1.0),
      'detail': detail,
    });
  }

  @override
  Future<void> stop() async {
    if (!_active) return;
    _active = false;
    await _call('exportBackgroundStop');
  }
}
