/// Platform picker/gallery bridge shared by Android (J2) and iOS
/// (K1). The native side copies picked media into app-private
/// storage and publishes finished exports to the gallery/Photos, so
/// FFmpeg always gets real filesystem paths and no broad storage
/// permission is ever requested.
abstract class NativeMediaBridge {
  /// Opens the gallery/photos picker ([gallery] true) or the system
  /// file picker and returns app-private copies of the chosen
  /// media. An empty list means the user cancelled — not an error.
  Future<List<String>> pickMedia({required bool gallery});

  /// Publishes a finished export at [path] to the gallery (Android
  /// MediaStore Movies/TongCut; iOS Photos). Returns the gallery
  /// URI / Photos local identifier.
  Future<String> publishExport(String path, String displayName);

  /// App-private directory imports/sample clips are staged in.
  Future<String> importsDir();

  /// App-private directory exports are encoded into before
  /// publishing.
  Future<String> exportsDir();

  /// App-private files/documents directory (bundled font pack
  /// install target, K2).
  Future<String> appFilesDir();
}
