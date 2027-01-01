/// Platform picker/gallery/app-directory bridge shared by Android
/// (J2) and iOS (K1, M2). Copy mode: the native side copies
/// picked media into app-private storage. Link mode (slice B):
/// the project references the original — Android persistable
/// `content://` URI permission, iOS security-scoped bookmark —
/// and the native side stages only a temporary working copy
/// where FFmpeg needs a real path. Either way no broad storage
/// permission is ever requested.
library;

import 'package:tongcut_core/tongcut_core.dart' as core;

/// One picked media item with its link/copy outcome.
class PickedMedia {
  const PickedMedia({
    required this.path,
    required this.mode,
    this.linkUri,
    this.linkBookmark,
    this.displayName,
  });

  /// Usable filesystem path right now: the app-private copy
  /// (copy mode), the resolved original (iOS link), or the
  /// staged working copy of the original (Android link —
  /// FFmpeg cannot read a `content://` URI; the working copy
  /// is cache, refreshed from the original on resolve, and
  /// deleting it never breaks the project link).
  final String path;

  /// What the user chose and the native side honoured. A
  /// picker that cannot link (e.g. iOS Photos) reports
  /// [core.MediaReferenceMode.copied] here even when link was
  /// requested, so the UI/status never claim a link that
  /// does not exist.
  final core.MediaReferenceMode mode;

  /// Durable link reference: Android `content://` URI with
  /// persistable read permission; iOS original file URL.
  final String? linkUri;

  /// iOS base64 security-scoped bookmark for [linkUri].
  final String? linkBookmark;

  final String? displayName;

  bool get isLinked => mode == core.MediaReferenceMode.linked;
}

abstract class NativeMediaBridge {
  /// Opens the gallery/photos picker ([gallery] true) or the
  /// system file picker honouring [mode] (link/copy choice,
  /// slice B) and returns the picked items. Empty = user
  /// cancelled — not an error. Default implementation wraps
  /// [pickMedia] as copies for bridges that predate link mode.
  Future<List<PickedMedia>> pickMediaDetailed({
    required bool gallery,
    required core.MediaReferenceMode mode,
  }) async {
    final paths = await pickMedia(gallery: gallery);
    return [
      for (final path in paths)
        PickedMedia(path: path, mode: core.MediaReferenceMode.copied),
    ];
  }

  /// Re-resolves a linked original to a usable path after
  /// relaunch/move: Android re-stages the working copy from
  /// the persistable URI (refreshing it when the original
  /// changed), iOS resolves the security-scoped bookmark and
  /// starts access. Null = link is broken (permission revoked,
  /// file deleted/moved beyond the bookmark) — the caller
  /// surfaces missing-media/relink, never a placeholder.
  Future<String?> resolveLinkedMedia({
    String? linkUri,
    String? linkBookmark,
  }) async => null;

  /// Opens the gallery/photos picker ([gallery] true) or the system
  /// file picker and returns app-private copies of the chosen
  /// media. An empty list means the user cancelled — not an error.
  Future<List<String>> pickMedia({required bool gallery});

  /// Publishes a finished video export at [path] to the gallery
  /// (Android MediaStore Movies/TongCut; iOS Photos). Returns the
  /// gallery URI / Photos local identifier.
  Future<String> publishExport(String path, String displayName);

  /// Publishes a finished photo export at [path] (PNG/JPEG) to the
  /// gallery (Android MediaStore Pictures/TongCut; iOS Photos as an
  /// image asset, not a video). Returns the gallery URI / Photos
  /// local identifier. Only call after the render file is complete:
  /// a partial photo must never reach the gallery.
  Future<String> publishPhoto(String path, String displayName);

  /// App-private directory imports/sample clips are staged in.
  Future<String> importsDir();

  /// App-private directory exports are encoded/rendered into before
  /// publishing.
  Future<String> exportsDir();

  /// App-private files/documents directory (bundled font pack
  /// install target, K2).
  Future<String> appFilesDir();

  /// Persistent app-support directory (M2): Android `filesDir`
  /// (internal app storage), iOS `Library/Application Support`.
  /// This is never a cache/temp directory — the OS does not purge
  /// it while the app is installed.
  Future<String> appSupportDir();

  /// Drafts directory inside app-support (M2): where `.tongcut`
  /// drafts, autosaves and photo sessions live on mobile. The
  /// native side creates it. There is deliberately no temp
  /// fallback: if this cannot be resolved, draft persistence fails
  /// honestly instead of silently writing drafts somewhere the OS
  /// may delete.
  Future<String> draftsDir();
}
