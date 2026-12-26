import 'dart:io';

import '../editor/android_media.dart';
import '../editor/ios_media.dart';
import '../editor/native_media_bridge.dart';
import 'draft_store.dart';

/// Mobile drafts directory resolution (M2).
///
/// On Android/iOS drafts live in the persistent app-support
/// directory reported by the `au.parmtech.tongcut/native_media`
/// platform channel (Android `filesDir/drafts`, iOS
/// `Library/Application Support/drafts`; the native side creates
/// it). There is **no temp/cache fallback on mobile**: if the
/// channel is missing, errors, or reports an empty/relative path,
/// resolution throws [DraftsDirectoryException] and the UI shows
/// that honestly instead of writing drafts somewhere the OS may
/// purge. Desktop keeps the synchronous rules in
/// [DraftStore.rootFor] (`$HOME/.tongcut/drafts`).
///
/// `$TONGCUT_DRAFTS_DIR` is an explicit override on every platform
/// (tests/dev); it is the only way mobile resolution skips the
/// channel, and it is never set implicitly.

/// Drafts directory could not be resolved. Carries the reason the
/// UI should show; never accompanied by a fallback directory.
class DraftsDirectoryException implements Exception {
  DraftsDirectoryException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? message : '$message (cause: $cause)';
}

/// The platform bridge for this device, or null on desktop.
NativeMediaBridge? defaultNativeBridge({bool? isAndroid, bool? isIOS}) {
  if (isAndroid ?? Platform.isAndroid) return AndroidNativeBridge();
  if (isIOS ?? Platform.isIOS) return IosNativeBridge();
  return null;
}

/// Resolves (and creates) the drafts directory for this platform.
///
/// Injectable for tests: [bridge], [isMobile], [environment] and
/// [systemTempPath] default to the real platform values.
Future<Directory> resolveDraftsDirectory({
  NativeMediaBridge? bridge,
  bool? isMobile,
  Map<String, String>? environment,
  String? systemTempPath,
}) async {
  final env = environment ?? Platform.environment;
  final mobile = isMobile ?? (Platform.isAndroid || Platform.isIOS);

  final override = env['TONGCUT_DRAFTS_DIR'];
  if (override != null && override.trim().isNotEmpty) {
    return _create(Directory(override.trim()));
  }

  if (!mobile) {
    return _create(
      DraftStore.rootFor(
        environment: env,
        isMobile: false,
        systemTempPath: systemTempPath ?? Directory.systemTemp.path,
      ),
    );
  }

  final native = bridge ?? defaultNativeBridge();
  if (native == null) {
    throw DraftsDirectoryException(
      'No platform bridge is available to locate the app-support '
      'drafts directory on this device. Drafts are not being '
      'written to a temporary folder.',
    );
  }
  final String path;
  try {
    path = await native.draftsDir();
  } catch (e) {
    throw DraftsDirectoryException(
      'The platform channel could not report the app-support '
      'drafts directory. Drafts are not being written to a '
      'temporary folder.',
      e,
    );
  }
  if (path.trim().isEmpty || !path.startsWith('/')) {
    throw DraftsDirectoryException(
      'The platform channel reported an unusable drafts directory '
      '("$path"). Drafts are not being written to a temporary '
      'folder.',
    );
  }
  try {
    return _create(Directory(path));
  } on FileSystemException catch (e) {
    throw DraftsDirectoryException(
      'The app-support drafts directory ($path) could not be '
      'created.',
      e,
    );
  }
}

Directory _create(Directory dir) {
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// Opens the default [DraftStore] for this platform: app-support
/// drafts on mobile (via the channel), desktop rules otherwise.
Future<DraftStore> openDefaultDraftStore({
  NativeMediaBridge? bridge,
  bool? isMobile,
  Map<String, String>? environment,
  String? systemTempPath,
  DateTime Function()? clock,
}) async {
  final root = await resolveDraftsDirectory(
    bridge: bridge,
    isMobile: isMobile,
    environment: environment,
    systemTempPath: systemTempPath,
  );
  return DraftStore(root, clock: clock);
}
