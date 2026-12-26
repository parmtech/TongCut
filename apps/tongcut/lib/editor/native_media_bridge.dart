/// Platform picker/gallery/app-directory bridge shared by Android
/// (J2) and iOS (K1, M2). The native side copies picked media into
/// app-private storage, publishes finished exports to the
/// gallery/Photos, and reports the app-support directories, so
/// FFmpeg and the draft store always get real filesystem paths and
/// no broad storage permission is ever requested.
abstract class NativeMediaBridge {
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
