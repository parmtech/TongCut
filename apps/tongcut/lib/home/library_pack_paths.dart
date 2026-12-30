import 'dart:convert';
import 'dart:io';

import 'drafts_directory.dart';

/// On-disk layout for installed library packs (slice 16).
///
/// Installed packs live in `library-packs/` beside the drafts
/// directory (app-support on mobile, `~/.tongcut/` on desktop —
/// the same rule as music/LUTs/fonts), one subdirectory per pack
/// id containing `pack.json` (the pack manifest without asset
/// payloads) plus the asset files at their manifest-relative
/// paths. `$TONGCUT_LIBRARY_PACKS_DIR` overrides the root (tests).
///
/// This file is deliberately dependency-light so the SVG/animated
/// sticker loaders can fall back to an installed pack file without
/// importing the whole pack catalogue (which imports them for
/// content validation).
Future<Directory> resolveLibraryPacksDirectory({
  Future<Directory> Function()? draftsDirectory,
  Map<String, String>? environment,
}) async {
  final env = environment ?? Platform.environment;
  final override = env['TONGCUT_LIBRARY_PACKS_DIR'];
  if (override != null && override.trim().isNotEmpty) {
    final dir = Directory(override.trim());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }
  final drafts = await (draftsDirectory?.call() ?? resolveDraftsDirectory());
  final dir = Directory('${drafts.parent.path}/library-packs');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// Finds an installed-pack asset file by its manifest-relative
/// [relativeFile] (e.g. `stickers/my-shape.svg`), or null when no
/// installed pack records that file. A stray file that no pack
/// manifest records is never returned — installed content is only
/// reachable through a validated pack manifest.
Future<File?> findInstalledPackAssetFile(
  String relativeFile, {
  Directory? packsRoot,
}) async {
  if (relativeFile.startsWith('/') ||
      relativeFile.contains('\\') ||
      relativeFile.split('/').contains('..')) {
    return null;
  }
  final root = packsRoot ?? await resolveLibraryPacksDirectory();
  if (!root.existsSync()) return null;
  final packDirs =
      root
          .listSync()
          .whereType<Directory>()
          .where(
            (d) => !d.uri.pathSegments
                .where((s) => s.isNotEmpty)
                .last
                .startsWith('.'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final packDir in packDirs) {
    final manifestFile = File('${packDir.path}/pack.json');
    if (!manifestFile.existsSync()) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(manifestFile.readAsStringSync());
    } on Object {
      continue;
    }
    if (decoded is! Map) continue;
    final assets = decoded['assets'];
    if (assets is! List) continue;
    final recorded = assets.any((a) => a is Map && a['file'] == relativeFile);
    if (!recorded) continue;
    final file = File('${packDir.path}/$relativeFile');
    if (file.existsSync()) return file;
  }
  return null;
}
