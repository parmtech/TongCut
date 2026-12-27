import 'dart:io';

import 'package:flutter/services.dart';

/// Native share sheet for a finished file (share/loop slice).
///
/// One Dart contract, honest per-platform behaviour:
///
/// - **Android**: `ACTION_SEND` chooser via a `FileProvider`
///   content URI (never a `file://` path, no storage permission).
/// - **iOS/iPad**: `UIActivityViewController`, anchored as a
///   popover on iPad so it cannot crash there.
/// - **macOS**: `NSSharingServicePicker` anchored to the window's
///   content view.
/// - **Windows / Linux**: there is no native share sheet wired in
///   TongCut on these platforms yet (Windows' share UI needs
///   packaged-app WinRT interop; Linux has no standard sheet), so
///   the fallback is stated plainly: the file's folder is opened
///   (Explorer with the file selected / the file manager at the
///   folder) and the file path is copied to the clipboard. The
///   result message says exactly that — it never claims a share
///   sheet appeared.
///
/// The native calls return once the sheet is *presented*; whether
/// the user then sent the file anywhere is the system's business
/// and is not claimed here. A missing/empty file is refused before
/// any platform call (fail closed: a partial export must never be
/// shared as if finished — callers only pass completed files).
enum SharePlatform { android, ios, macos, windows, linux, other }

SharePlatform currentSharePlatform() {
  if (Platform.isAndroid) return SharePlatform.android;
  if (Platform.isIOS) return SharePlatform.ios;
  if (Platform.isMacOS) return SharePlatform.macos;
  if (Platform.isWindows) return SharePlatform.windows;
  if (Platform.isLinux) return SharePlatform.linux;
  return SharePlatform.other;
}

extension SharePlatformLabel on SharePlatform {
  String get label => switch (this) {
    SharePlatform.android => 'Android',
    SharePlatform.ios => 'iPhone/iPad',
    SharePlatform.macos => 'macOS',
    SharePlatform.windows => 'Windows',
    SharePlatform.linux => 'Linux',
    SharePlatform.other => 'this platform',
  };

  /// True where a real OS share sheet is wired.
  bool get hasNativeShareSheet => switch (this) {
    SharePlatform.android || SharePlatform.ios || SharePlatform.macos => true,
    SharePlatform.windows ||
    SharePlatform.linux ||
    SharePlatform.other => false,
  };
}

enum ShareOutcome {
  /// The OS share sheet was presented (user may still cancel).
  nativeSheetShown,

  /// No native sheet on this platform: folder opened + path copied.
  fallbackFolderOpened,

  /// Folder could not be opened, but the path was copied.
  fallbackPathCopied,

  /// Nothing was shared; [ShareResult.message] says why.
  failed,
}

class ShareResult {
  const ShareResult({
    required this.outcome,
    required this.path,
    required this.message,
  });

  final ShareOutcome outcome;
  final String path;

  /// User-facing, honest description of what actually happened.
  final String message;

  bool get ok => outcome != ShareOutcome.failed;
}

/// Shares one finished file. Injectable in tests.
abstract class ShareService {
  SharePlatform get platform;
  bool get hasNativeShareSheet;
  Future<ShareResult> shareFile(String path, {String? subject, String? text});
}

/// MIME type for the share intent/activity, by extension. Template
/// files are JSON; exports keep their real container type so the
/// receiving app can open them. Unknown extensions are
/// `application/octet-stream`, never guessed as video.
String mimeTypeForSharePath(String path) {
  final name = path.split(RegExp(r'[/\\]')).last.toLowerCase();
  if (name.endsWith('.tongcut-template.json') || name.endsWith('.json')) {
    return 'application/json';
  }
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot + 1);
  return switch (ext) {
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'webm' => 'video/webm',
    'mkv' => 'video/x-matroska',
    'gif' => 'image/gif',
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'mp3' => 'audio/mpeg',
    'wav' => 'audio/wav',
    'm4a' => 'audio/mp4',
    'srt' => 'application/x-subrip',
    _ => 'application/octet-stream',
  };
}

/// The honest desktop fallback command: Windows Explorer with the
/// file selected, Linux file manager at the containing folder
/// (`xdg-open` has no select-file verb). Null where no fallback
/// command exists.
({String executable, List<String> arguments})? fallbackRevealCommand(
  SharePlatform platform,
  String path,
) {
  switch (platform) {
    case SharePlatform.windows:
      return (executable: 'explorer.exe', arguments: ['/select,', path]);
    case SharePlatform.linux:
      final slash = path.lastIndexOf('/');
      final dir = slash > 0 ? path.substring(0, slash) : '.';
      return (executable: 'xdg-open', arguments: [dir]);
    default:
      return null;
  }
}

typedef ShareProcessRunner = Future<int> Function(
  String executable,
  List<String> arguments,
);
typedef ShareClipboardWriter = Future<void> Function(String text);

/// Default [ShareService]: method channel
/// `au.parmtech.tongcut/share` (`shareFile` {path, mimeType,
/// subject, text} -> true once presented) on Android/iOS/macOS,
/// folder+clipboard fallback on Windows/Linux.
class PlatformShareService implements ShareService {
  PlatformShareService({
    SharePlatform? platform,
    MethodChannel? channel,
    ShareProcessRunner? processRunner,
    ShareClipboardWriter? clipboardWriter,
  }) : platform = platform ?? currentSharePlatform(),
       _channel = channel ?? const MethodChannel(channelName),
       _processRunner = processRunner ?? _runDetached,
       _clipboardWriter = clipboardWriter ?? _copyToClipboard;

  static const String channelName = 'au.parmtech.tongcut/share';

  @override
  final SharePlatform platform;
  final MethodChannel _channel;
  final ShareProcessRunner _processRunner;
  final ShareClipboardWriter _clipboardWriter;

  @override
  bool get hasNativeShareSheet => platform.hasNativeShareSheet;

  static Future<int> _runDetached(
    String executable,
    List<String> arguments,
  ) async {
    final process = await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.detached,
    );
    return process.pid;
  }

  static Future<void> _copyToClipboard(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  @override
  Future<ShareResult> shareFile(
    String path, {
    String? subject,
    String? text,
  }) async {
    final file = File(path);
    if (!file.existsSync() || file.lengthSync() == 0) {
      return ShareResult(
        outcome: ShareOutcome.failed,
        path: path,
        message:
            'Nothing to share: $path does not exist or is empty. '
            'Finish the export first.',
      );
    }
    if (hasNativeShareSheet) {
      try {
        final shown = await _channel.invokeMethod<bool>('shareFile', {
          'path': path,
          'mimeType': mimeTypeForSharePath(path),
          'subject': subject,
          'text': text,
        });
        if (shown == true) {
          return ShareResult(
            outcome: ShareOutcome.nativeSheetShown,
            path: path,
            message: 'Share sheet opened for ${path.split('/').last}.',
          );
        }
        return ShareResult(
          outcome: ShareOutcome.failed,
          path: path,
          message:
              'The ${platform.label} share sheet did not open. '
              'The file is at $path.',
        );
      } on MissingPluginException {
        return ShareResult(
          outcome: ShareOutcome.failed,
          path: path,
          message:
              'No share sheet is wired in this ${platform.label} '
              'build. The file is at $path.',
        );
      } on PlatformException catch (e) {
        return ShareResult(
          outcome: ShareOutcome.failed,
          path: path,
          message:
              'Sharing failed on ${platform.label}: '
              '${e.message ?? e.code}. The file is at $path.',
        );
      }
    }
    // Windows/Linux/other fallback, stated as what it is.
    var copied = false;
    try {
      await _clipboardWriter(path);
      copied = true;
    } on Exception {
      copied = false;
    }
    final command = fallbackRevealCommand(platform, path);
    var opened = false;
    if (command != null) {
      try {
        await _processRunner(command.executable, command.arguments);
        opened = true;
      } on Exception {
        opened = false;
      }
    }
    final noSheet =
        'TongCut has no native share sheet on ${platform.label} yet';
    if (opened) {
      return ShareResult(
        outcome: ShareOutcome.fallbackFolderOpened,
        path: path,
        message:
            '$noSheet — opened the folder'
            '${platform == SharePlatform.windows ? ' with the file selected' : ''}'
            '${copied ? ' and copied the file path' : ''} so you can '
            'send it from there: $path',
      );
    }
    if (copied) {
      return ShareResult(
        outcome: ShareOutcome.fallbackPathCopied,
        path: path,
        message:
            '$noSheet and the folder could not be opened — copied '
            'the file path instead: $path',
      );
    }
    return ShareResult(
      outcome: ShareOutcome.failed,
      path: path,
      message:
          '$noSheet, and neither the folder nor the clipboard was '
          'available. The file is at $path.',
    );
  }
}
