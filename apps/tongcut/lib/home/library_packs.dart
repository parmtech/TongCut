import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as packassets;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;

import '../editor/animated_sticker.dart';
import '../editor/colour_grade.dart';
import '../editor/music_library.dart';
import '../editor/sfx_library.dart';
import '../editor/svg_sticker.dart';
import 'library_pack_paths.dart';
import 'template_catalog.dart';

/// Downloadable library packs (slice 16, tally 8.5): a pack is one
/// user-picked local file, `*.tongcut-pack.json` — there is no
/// store, server, account or network download in TongCut, and this
/// system does not invent one. A pack file downloaded (or copied)
/// by the user from anywhere can be imported in Settings; it is
/// validated fail-closed, installed into app storage, merged into
/// every library catalogue (templates, filters, transitions,
/// stickers, text styles, music, SFX, LUTs) and can be uninstalled.
///
/// Format `tongcut-asset-pack` v1 (declarative assets only, no
/// code):
///
/// ```json
/// {
///   "format": "tongcut-asset-pack", "formatVersion": 1,
///   "packId": "my-pack", "name": "My Pack", "version": "1.0.0",
///   "assets": [{
///     "id": "filter-my-look", "kind": "filter", "name": "My Look",
///     "file": "filters/my-look.json", "sha256": "<hex>",
///     "bytes": 123, "meta": {...},
///     "licenceRecord": { ...complete record... },
///     "dataBase64": "..."
///   }]
/// }
/// ```
///
/// Licence records may instead be deduplicated like the starter
/// manifest: a top-level `"licenceRecords": [{...complete...}]`
/// table plus `"licenceRef": <index>` per asset. Both encodings
/// import (old inline packs keep working); an unknown
/// `licenceRef`, or a record given both ways, is refused by name.
/// [encodeLibraryPack] still writes the inline encoding, so packs
/// exported here also import into older TongCut builds.
///
/// Asset ids/files follow the starter-pack conventions
/// (`filter-<id>` in `filters/<id>.json`, `sticker-word-<id>` in
/// `stickers/word-<id>.json`, `lut-<id>` in `luts/lut-<id>.cube`,
/// ...), so an id collision with the bundled pack or another
/// installed pack is detectable and refused by name instead of
/// silently shadowing a catalogue entry. Every asset's content is
/// parsed through the same model the editor preview/export use
/// (filter/transition/template/text-style/word-sticker parsers,
/// SVG + animated-sticker parsers, `.cube` parser, WAV verifier),
/// its SHA-256 and size must match the manifest, and its licence
/// record must be complete. Unknown kinds/keys, path traversal,
/// oversize packs/assets, script/code keys and external references
/// are all refused with the asset named; nothing is installed on
/// any refusal.
const String kLibraryPackFormat = 'tongcut-asset-pack';
const int kLibraryPackFormatVersion = 1;

/// Size caps (fail closed, named): a pack is library content, not
/// a media archive.
const int kLibraryPackMaxFileBytes = 64 * 1024 * 1024;
const int kLibraryPackMaxAssetBytes = 16 * 1024 * 1024;

/// Asset-count cap: sized for the 10,000-template catalogue
/// architecture (slice D) — a pack may carry a whole category
/// library. The byte caps below still bound total size, and every
/// asset is hash/licence/content validated before install.
const int kLibraryPackMaxAssets = 10000;

/// Font ids a pack word sticker / text style may name: the bundled
/// OFL font pack only (a pack cannot smuggle a font or reference
/// one that export cannot burn in).
const Set<String> kLibraryPackFontIds = {
  'noto-sans',
  'noto-sans-bold',
  'noto-sans-gurmukhi',
  'noto-sans-gurmukhi-bold',
  'noto-sans-devanagari',
  'noto-sans-devanagari-bold',
  'bebas-neue',
};

/// A named, user-showable pack refusal/failure.
class LibraryPackException implements Exception {
  LibraryPackException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One installed pack: its manifest identity + asset records and
/// the directory its files live in (persisted across restarts).
class InstalledLibraryPack {
  const InstalledLibraryPack({
    required this.packId,
    required this.name,
    required this.version,
    required this.directory,
    required this.assets,
  });

  final String packId;
  final String name;
  final String version;
  final Directory directory;
  final List<packassets.PackAsset> assets;

  int get totalBytes => assets.fold<int>(0, (sum, a) => sum + a.bytes);

  File fileFor(packassets.PackAsset asset) =>
      File('${directory.path}/${asset.file}');

  List<packassets.PackAsset> ofKind(packassets.AssetKind kind) =>
      assets.where((a) => a.kind == kind).toList();
}

/// Settings-listing entry: a pack, or a named error for a pack
/// directory that no longer validates (so it can still be shown
/// and uninstalled instead of silently vanishing).
class LibraryPackListing {
  const LibraryPackListing({required this.packId, this.pack, this.error});
  final String packId;
  final InstalledLibraryPack? pack;
  final String? error;
}

final _packIdRe = RegExp(r'^[a-z0-9][a-z0-9-]{1,63}$');
final _versionRe = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');
final _docIdRe = RegExp(r'^[a-z0-9][a-z0-9-]*$');

int comparePackVersions(String a, String b) {
  List<int> parts(String v) => _versionRe
      .firstMatch(v)!
      .groups([1, 2, 3])
      .map((g) => int.parse(g!))
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

/// Expected (manifest-id prefix, file) for a document [docId] of
/// [kind]/[format]; the starter-pack layout every pack must follow.
(String, String) _expectedLayout(
  packassets.AssetKind kind,
  String docId,
  String format,
) {
  return switch ((kind, format)) {
    (packassets.AssetKind.template, _) => (
      'template-$docId',
      'templates/$docId.json',
    ),
    (packassets.AssetKind.filter, _) => (
      'filter-$docId',
      'filters/$docId.json',
    ),
    (packassets.AssetKind.transition, _) => (
      'transition-$docId',
      'transitions/$docId.json',
    ),
    (packassets.AssetKind.textStyle, _) => (
      'text-style-$docId',
      'text-styles/$docId.json',
    ),
    (packassets.AssetKind.sticker, 'svg') => (
      'sticker-$docId',
      'stickers/$docId.svg',
    ),
    (packassets.AssetKind.sticker, 'word') => (
      'sticker-word-$docId',
      'stickers/word-$docId.json',
    ),
    (packassets.AssetKind.sticker, 'animated') => (
      'sticker-anim-$docId',
      'stickers/anim-$docId.json',
    ),
    (packassets.AssetKind.music, 'parameterised') => (
      'music-$docId',
      'music/$docId.json',
    ),
    (packassets.AssetKind.music, _) => ('music-$docId', 'music/$docId.wav'),
    (packassets.AssetKind.sfx, _) => ('sfx-$docId', 'sfx/$docId.wav'),
    (packassets.AssetKind.lut, _) => ('lut-$docId', 'luts/lut-$docId.cube'),
    _ => throw LibraryPackException(
      'Unsupported asset kind/format: ${kind.name}/$format',
    ),
  };
}

void _rejectCodeKeys(Object? value, String where) {
  const banned = {
    'script',
    'code',
    'exec',
    'command',
    'url',
    'href',
    'src',
    'path',
    'expression',
    'eval',
  };
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString().toLowerCase();
      if (banned.contains(key)) {
        throw LibraryPackException(
          '$where: key "${entry.key}" is not allowed in a declarative '
          'asset pack (no code, no external references)',
        );
      }
      _rejectCodeKeys(entry.value, where);
    }
  } else if (value is List) {
    for (final item in value) {
      _rejectCodeKeys(item, where);
    }
  } else if (value is String && value.contains('://')) {
    throw LibraryPackException(
      '$where: external reference "$value" is not allowed in an '
      'asset pack',
    );
  }
}

Map<String, Object?> _jsonObject(Uint8List bytes, String where) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } on Object catch (e) {
    throw LibraryPackException('$where: not valid UTF-8 JSON ($e)');
  }
  if (decoded is! Map) {
    throw LibraryPackException('$where: JSON document is not an object');
  }
  final map = decoded.map((k, v) => MapEntry(k.toString(), v));
  _rejectCodeKeys(map, where);
  return map;
}

/// Validates one asset's content through the same parser preview/
/// export use, and that its internal document id is [docId].
/// [knownFilterIds]/[knownTransitionIds]/[knownTextStyleIds] are
/// the bundled + same-pack ids a template may reference.
void _validateAssetContent(
  packassets.PackAsset asset,
  String docId,
  Uint8List bytes, {
  required Set<String> knownFilterIds,
  required Set<String> knownTransitionIds,
  required Set<String> knownTextStyleIds,
}) {
  final where = 'Asset ${asset.id} (${asset.file})';
  try {
    switch (asset.kind) {
      case packassets.AssetKind.filter:
        final doc = _jsonObject(bytes, where);
        final preset = packassets.FilterPreset.fromJson(doc);
        if (preset.id != docId) {
          throw LibraryPackException(
            '$where: document id "${preset.id}" does not match "$docId"',
          );
        }
      case packassets.AssetKind.transition:
        final doc = _jsonObject(bytes, where);
        final preset = packassets.TransitionPreset.fromJson(doc);
        if (preset.id != docId) {
          throw LibraryPackException(
            '$where: document id "${preset.id}" does not match "$docId"',
          );
        }
      case packassets.AssetKind.template:
        final doc = _jsonObject(bytes, where);
        final template = packassets.TemplateDef.fromJson(doc);
        if (template.id != docId) {
          throw LibraryPackException(
            '$where: document id "${template.id}" does not match "$docId"',
          );
        }
        if (!knownFilterIds.contains(template.filterId)) {
          throw LibraryPackException(
            '$where: template references unknown filter '
            '"${template.filterId}"',
          );
        }
        for (final slot in template.slots) {
          if (!knownTransitionIds.contains(slot.transitionIn)) {
            throw LibraryPackException(
              '$where: template slot ${slot.index} references unknown '
              'transition "${slot.transitionIn}"',
            );
          }
        }
        if (template.textStyleId.isNotEmpty &&
            !knownTextStyleIds.contains(template.textStyleId)) {
          throw LibraryPackException(
            '$where: template references unknown text style '
            '"${template.textStyleId}"',
          );
        }
      case packassets.AssetKind.textStyle:
        final doc = _jsonObject(bytes, where);
        final style = packassets.TextStylePreset.fromJson(doc);
        if (style.id != docId) {
          throw LibraryPackException(
            '$where: document id "${style.id}" does not match "$docId"',
          );
        }
        if (!kLibraryPackFontIds.contains(style.fontId)) {
          throw LibraryPackException(
            '$where: text style names unbundled font "${style.fontId}"',
          );
        }
      case packassets.AssetKind.sticker:
        final format = asset.meta['format'];
        if (format == 'svg') {
          parseSvgSticker(utf8.decode(bytes));
        } else if (format == 'word') {
          final doc = _jsonObject(bytes, where);
          final sticker = packassets.WordSticker.fromJson(doc);
          if (sticker.id != docId) {
            throw LibraryPackException(
              '$where: document id "${sticker.id}" does not match "$docId"',
            );
          }
          if (!kLibraryPackFontIds.contains(sticker.fontId)) {
            throw LibraryPackException(
              '$where: word sticker names unbundled font '
              '"${sticker.fontId}"',
            );
          }
        } else if (format == 'animated') {
          final sticker = parseAnimatedSticker(utf8.decode(bytes));
          if (sticker.id != docId) {
            throw LibraryPackException(
              '$where: document id "${sticker.id}" does not match "$docId"',
            );
          }
        } else {
          throw LibraryPackException(
            '$where: sticker meta.format must be svg, word or animated, '
            'got "$format"',
          );
        }
      case packassets.AssetKind.music:
        final track = BundledMusicTrack.fromPackAsset(asset);
        if (track.isParameterised) {
          // Parameterised loop definition (slice J): parse through
          // the same model install synthesises with, require the
          // definition to agree with the manifest metadata, and
          // prove the synthesised WAV verifies — a pack cannot
          // advertise one loop and synthesise another.
          final doc = _jsonObject(bytes, where);
          final preset = packassets.MusicLoopPreset.fromJson(doc);
          if (preset.id != docId) {
            throw LibraryPackException(
              '$where: document id "${preset.id}" does not match "$docId"',
            );
          }
          final problems = preset.metaProblems(asset.meta);
          if (problems.isNotEmpty) {
            throw LibraryPackException(
              '$where: definition/manifest mismatch: '
              '${problems.join('; ')}',
            );
          }
          verifyMusicWav(track, preset.synthesizeWav());
        } else {
          verifyMusicWav(track, bytes);
        }
      case packassets.AssetKind.sfx:
        final effect = BundledSfx.fromPackAsset(asset);
        verifySfxWav(effect, bytes);
      case packassets.AssetKind.lut:
        final lut = colour.CubeLut.parse(utf8.decode(bytes));
        final declared = asset.meta['size'];
        if (declared is num && declared.round() != lut.size) {
          throw LibraryPackException(
            '$where: LUT size ${lut.size} does not match manifest '
            'meta.size $declared',
          );
        }
    }
  } on LibraryPackException {
    rethrow;
  } on Object catch (e) {
    throw LibraryPackException('$where: content refused: $e');
  }
}

/// A parsed, fully validated pack file ready to install.
class ParsedLibraryPack {
  const ParsedLibraryPack({
    required this.packId,
    required this.name,
    required this.version,
    required this.assets,
    required this.bytesByFile,
  });
  final String packId;
  final String name;
  final String version;
  final List<packassets.PackAsset> assets;
  final Map<String, Uint8List> bytesByFile;
}

/// Parses + validates a `.tongcut-pack.json` document. Throws
/// [LibraryPackException] naming the exact refusal; nothing is
/// written anywhere by this function.
ParsedLibraryPack parseLibraryPack(
  Uint8List fileBytes, {
  required Set<String> bundledFilterIds,
  required Set<String> bundledTransitionIds,
  required Set<String> bundledTextStyleIds,
}) {
  if (fileBytes.length > kLibraryPackMaxFileBytes) {
    throw LibraryPackException(
      'Pack file is ${fileBytes.length} bytes, over the '
      '$kLibraryPackMaxFileBytes-byte limit; refusing',
    );
  }
  final doc = _jsonObject(fileBytes, 'Pack file');
  const topKeys = {
    'format',
    'formatVersion',
    'packId',
    'name',
    'version',
    'licenceRecords',
    'assets',
  };
  for (final key in doc.keys) {
    if (!topKeys.contains(key)) {
      throw LibraryPackException('Pack file: unknown key "$key"; refusing');
    }
  }
  if (doc['format'] != kLibraryPackFormat) {
    throw LibraryPackException(
      'Not a TongCut asset pack (format "${doc['format']}")',
    );
  }
  if (doc['formatVersion'] != kLibraryPackFormatVersion) {
    throw LibraryPackException(
      'Unsupported pack formatVersion ${doc['formatVersion']} '
      '(this TongCut reads version $kLibraryPackFormatVersion)',
    );
  }
  final packId = doc['packId'];
  if (packId is! String || !_packIdRe.hasMatch(packId)) {
    throw LibraryPackException(
      'Pack packId "$packId" must be lowercase letters/digits/hyphens',
    );
  }
  if (packId == 'tongcut-starter') {
    throw LibraryPackException(
      'Pack id "tongcut-starter" is the bundled pack; refusing',
    );
  }
  final name = doc['name'];
  if (name is! String || name.trim().isEmpty || name.length > 120) {
    throw LibraryPackException('Pack name is missing or too long');
  }
  final version = doc['version'];
  if (version is! String || !_versionRe.hasMatch(version)) {
    throw LibraryPackException(
      'Pack version "$version" must be MAJOR.MINOR.PATCH',
    );
  }
  final rawAssets = doc['assets'];
  if (rawAssets is! List || rawAssets.isEmpty) {
    throw LibraryPackException('Pack has no assets');
  }
  if (rawAssets.length > kLibraryPackMaxAssets) {
    throw LibraryPackException(
      'Pack has ${rawAssets.length} assets, over the '
      '$kLibraryPackMaxAssets limit; refusing',
    );
  }

  // Deduplicated licence table (new encoding) or empty when every
  // asset carries its record inline (old packs). Malformed table
  // or an unknown licenceRef below refuses the whole pack.
  final List<packassets.LicenceRecord> licenceRecords;
  try {
    licenceRecords = packassets.licenceRecordsFromJson(doc['licenceRecords']);
  } on Object catch (e) {
    throw LibraryPackException('Pack file refused: $e');
  }

  final parsedAssets = <packassets.PackAsset>[];
  final bytesByFile = <String, Uint8List>{};
  final seenIds = <String>{};
  final seenFiles = <String>{};
  var totalBytes = 0;
  const assetKeys = {
    'id',
    'kind',
    'name',
    'file',
    'sha256',
    'bytes',
    'meta',
    'licenceRecord',
    'licenceRef',
    'dataBase64',
  };
  for (final raw in rawAssets) {
    if (raw is! Map) {
      throw LibraryPackException('Pack asset entry is not an object');
    }
    final entry = raw.map((k, v) => MapEntry(k.toString(), v));
    for (final key in entry.keys) {
      if (!assetKeys.contains(key)) {
        throw LibraryPackException(
          'Pack asset ${entry['id']}: unknown key "$key"; refusing',
        );
      }
    }
    final packassets.PackAsset asset;
    try {
      asset = packassets.PackAsset.fromJson(
        entry,
        licenceRecords: licenceRecords,
      );
    } on Object catch (e) {
      throw LibraryPackException('Pack asset refused: $e');
    }
    final where = 'Asset ${asset.id}';
    if (!seenIds.add(asset.id)) {
      throw LibraryPackException('$where: duplicate asset id in pack');
    }
    if (!seenFiles.add(asset.file)) {
      throw LibraryPackException('$where: duplicate asset file ${asset.file}');
    }
    if (asset.name.trim().isEmpty) {
      throw LibraryPackException('$where: empty name');
    }
    // Path safety first, by name, before any layout check.
    if (asset.file.startsWith('/') ||
        asset.file.contains('\\') ||
        asset.file.split('/').contains('..') ||
        asset.file.split('/').contains('.')) {
      throw LibraryPackException(
        '$where: unsafe file path "${asset.file}" (path traversal refused)',
      );
    }
    final licenceProblems = asset.licenceRecord.problems(asset.id);
    if (licenceProblems.isNotEmpty) {
      throw LibraryPackException(
        '$where: licence record incomplete: ${licenceProblems.join('; ')}',
      );
    }
    _rejectCodeKeys(asset.meta, where);
    // Document id + exact starter-pack layout for the kind/format.
    final format = asset.meta['format'] is String
        ? asset.meta['format'] as String
        : '';
    final fileBase = asset.file.split('/').last;
    final docId = switch ((asset.kind, format)) {
      (packassets.AssetKind.sticker, 'word') =>
        fileBase.startsWith('word-') && fileBase.endsWith('.json')
            ? fileBase.substring(5, fileBase.length - 5)
            : '',
      (packassets.AssetKind.sticker, 'animated') =>
        fileBase.startsWith('anim-') && fileBase.endsWith('.json')
            ? fileBase.substring(5, fileBase.length - 5)
            : '',
      (packassets.AssetKind.lut, _) =>
        fileBase.startsWith('lut-') && fileBase.endsWith('.cube')
            ? fileBase.substring(4, fileBase.length - 5)
            : '',
      _ =>
        fileBase.contains('.')
            ? fileBase.substring(0, fileBase.lastIndexOf('.'))
            : '',
    };
    if (!_docIdRe.hasMatch(docId)) {
      throw LibraryPackException(
        '$where: cannot derive a valid document id from ${asset.file}',
      );
    }
    final (expectedId, expectedFile) = _expectedLayout(
      asset.kind,
      docId,
      format,
    );
    if (asset.id != expectedId || asset.file != expectedFile) {
      throw LibraryPackException(
        '$where: expected id "$expectedId" at "$expectedFile" for a '
        '${asset.kind.name} asset, got "${asset.id}" at "${asset.file}"',
      );
    }
    if (asset.bytes <= 0 || asset.bytes > kLibraryPackMaxAssetBytes) {
      throw LibraryPackException(
        '$where: declared size ${asset.bytes} is outside '
        '1..$kLibraryPackMaxAssetBytes bytes; refusing',
      );
    }
    final data = entry['dataBase64'];
    if (data is! String || data.isEmpty) {
      throw LibraryPackException('$where: dataBase64 missing');
    }
    final Uint8List bytes;
    try {
      bytes = base64Decode(data);
    } on Object {
      throw LibraryPackException('$where: dataBase64 is not valid base64');
    }
    if (base64Encode(bytes) != data) {
      throw LibraryPackException('$where: dataBase64 is not canonical');
    }
    if (bytes.length != asset.bytes) {
      throw LibraryPackException(
        '$where: decoded size ${bytes.length} does not match manifest '
        'bytes ${asset.bytes}',
      );
    }
    final hash = packassets.sha256Hex(bytes);
    if (hash != asset.sha256) {
      throw LibraryPackException(
        '$where: SHA-256 mismatch (manifest ${asset.sha256}, '
        'actual $hash); refusing',
      );
    }
    totalBytes += bytes.length;
    if (totalBytes > kLibraryPackMaxFileBytes) {
      throw LibraryPackException(
        'Pack assets total over $kLibraryPackMaxFileBytes bytes; refusing',
      );
    }
    parsedAssets.add(asset);
    bytesByFile[asset.file] = bytes;
  }

  // Content validation last, with template references resolved
  // against bundled + same-pack ids.
  Set<String> docIds(packassets.AssetKind kind, String prefix) => {
    for (final a in parsedAssets)
      if (a.kind == kind && a.id.startsWith(prefix))
        a.id.substring(prefix.length),
  };
  final knownFilters = {
    ...bundledFilterIds,
    ...docIds(packassets.AssetKind.filter, 'filter-'),
  };
  final knownTransitions = {
    ...bundledTransitionIds,
    ...docIds(packassets.AssetKind.transition, 'transition-'),
  };
  final knownStyles = {
    ...bundledTextStyleIds,
    ...docIds(packassets.AssetKind.textStyle, 'text-style-'),
  };
  for (final asset in parsedAssets) {
    final format = asset.meta['format'] is String
        ? asset.meta['format'] as String
        : '';
    final prefix = switch ((asset.kind, format)) {
      (packassets.AssetKind.template, _) => 'template-',
      (packassets.AssetKind.filter, _) => 'filter-',
      (packassets.AssetKind.transition, _) => 'transition-',
      (packassets.AssetKind.textStyle, _) => 'text-style-',
      (packassets.AssetKind.sticker, 'word') => 'sticker-word-',
      (packassets.AssetKind.sticker, 'animated') => 'sticker-anim-',
      (packassets.AssetKind.sticker, _) => 'sticker-',
      (packassets.AssetKind.music, _) => 'music-',
      (packassets.AssetKind.sfx, _) => 'sfx-',
      (packassets.AssetKind.lut, _) => 'lut-',
    };
    _validateAssetContent(
      asset,
      asset.id.substring(prefix.length),
      bytesByFile[asset.file]!,
      knownFilterIds: knownFilters,
      knownTransitionIds: knownTransitions,
      knownTextStyleIds: knownStyles,
    );
  }
  return ParsedLibraryPack(
    packId: packId,
    name: name.trim(),
    version: version,
    assets: parsedAssets,
    bytesByFile: bytesByFile,
  );
}

/// Encodes a pack file (used by tests and pack authors in-repo;
/// the app itself only imports).
Uint8List encodeLibraryPack({
  required String packId,
  required String name,
  required String version,
  required List<({packassets.PackAsset asset, Uint8List bytes})> entries,
}) {
  return utf8.encode(
    jsonEncode({
      'format': kLibraryPackFormat,
      'formatVersion': kLibraryPackFormatVersion,
      'packId': packId,
      'name': name,
      'version': version,
      'assets': [
        for (final e in entries)
          {
            'id': e.asset.id,
            'kind': e.asset.kind.name,
            'name': e.asset.name,
            'file': e.asset.file,
            'sha256': e.asset.sha256,
            'bytes': e.asset.bytes,
            'meta': e.asset.meta,
            'licenceRecord': e.asset.licenceRecord.toJson(),
            'dataBase64': base64Encode(e.bytes),
          },
      ],
    }),
  );
}

/// Installed-pack store over one root directory.
class LibraryPackStore {
  LibraryPackStore(this.root);

  final Directory root;

  static Future<LibraryPackStore> resolve({
    Future<Directory> Function()? draftsDirectory,
  }) async => LibraryPackStore(
    await resolveLibraryPacksDirectory(draftsDirectory: draftsDirectory),
  );

  Directory _packDir(String packId) => Directory('${root.path}/$packId');

  /// Every installed pack, hash-verified. A corrupt pack throws
  /// [LibraryPackException] naming it — catalogues fail closed
  /// rather than offering unverified content.
  Future<List<InstalledLibraryPack>> listInstalled() async {
    final listings = await listForSettings();
    final packs = <InstalledLibraryPack>[];
    for (final listing in listings) {
      if (listing.error != null) {
        throw LibraryPackException(
          'Installed pack "${listing.packId}" is not usable: '
          '${listing.error}',
        );
      }
      packs.add(listing.pack!);
    }
    return packs;
  }

  /// Lenient listing for Settings: corrupt packs appear with their
  /// error so the user can uninstall them.
  Future<List<LibraryPackListing>> listForSettings() async {
    if (!root.existsSync()) return const [];
    final dirs =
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
    final out = <LibraryPackListing>[];
    for (final dir in dirs) {
      final packId = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
      try {
        out.add(
          LibraryPackListing(packId: packId, pack: await _readInstalled(dir)),
        );
      } on Object catch (e) {
        out.add(LibraryPackListing(packId: packId, error: '$e'));
      }
    }
    return out;
  }

  Future<InstalledLibraryPack> _readInstalled(Directory dir) async {
    final manifestFile = File('${dir.path}/pack.json');
    if (!manifestFile.existsSync()) {
      throw LibraryPackException('pack.json missing');
    }
    final doc = _jsonObject(
      await manifestFile.readAsBytes(),
      'Installed pack ${dir.path}',
    );
    if (doc['format'] != kLibraryPackFormat ||
        doc['formatVersion'] != kLibraryPackFormatVersion) {
      throw LibraryPackException('pack.json format/version not recognised');
    }
    final packId = doc['packId'];
    final name = doc['name'];
    final version = doc['version'];
    final rawAssets = doc['assets'];
    if (packId is! String ||
        name is! String ||
        version is! String ||
        rawAssets is! List) {
      throw LibraryPackException('pack.json identity fields invalid');
    }
    // Installed packs are written with inline licence records;
    // the deduplicated table encoding is accepted too, and an
    // unknown licenceRef fails closed naming the pack.
    final List<packassets.LicenceRecord> licenceRecords;
    try {
      licenceRecords = packassets.licenceRecordsFromJson(doc['licenceRecords']);
    } on Object catch (e) {
      throw LibraryPackException('Installed pack ${dir.path} refused: $e');
    }
    final parsed = <packassets.PackAsset>[];
    for (final raw in rawAssets) {
      if (raw is! Map) {
        throw LibraryPackException('pack.json asset entry invalid');
      }
      final packassets.PackAsset asset;
      try {
        asset = packassets.PackAsset.fromJson(
          raw.map((k, v) => MapEntry(k.toString(), v)),
          licenceRecords: licenceRecords,
        );
      } on Object catch (e) {
        throw LibraryPackException(
          'Installed pack ${dir.path} asset refused: $e',
        );
      }
      if (asset.file.startsWith('/') ||
          asset.file.contains('\\') ||
          asset.file.split('/').contains('..')) {
        throw LibraryPackException(
          'Asset ${asset.id}: unsafe file path "${asset.file}"',
        );
      }
      final file = File('${dir.path}/${asset.file}');
      if (!file.existsSync()) {
        throw LibraryPackException('Asset ${asset.id}: file missing');
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != asset.bytes ||
          packassets.sha256Hex(bytes) != asset.sha256) {
        throw LibraryPackException(
          'Asset ${asset.id}: installed file does not match its '
          'manifest SHA-256/size',
        );
      }
      final problems = asset.licenceRecord.problems(asset.id);
      if (problems.isNotEmpty) {
        throw LibraryPackException(
          'Asset ${asset.id}: licence record incomplete',
        );
      }
      parsed.add(asset);
    }
    return InstalledLibraryPack(
      packId: packId,
      name: name,
      version: version,
      directory: dir,
      assets: parsed,
    );
  }

  /// Imports the pack file at [path] (user-picked local file).
  /// Validates fail-closed, checks version/id conflicts against
  /// the bundled pack and other installed packs, then installs
  /// atomically (staging directory + rename; an upgrade swaps the
  /// old version out only once the new one is complete).
  Future<InstalledLibraryPack> importPackFile(
    String path, {
    AssetBundle? bundle,
  }) async {
    final file = File(path.trim());
    if (!file.existsSync()) {
      throw LibraryPackException('Pack file not found: $path');
    }
    if (file.lengthSync() > kLibraryPackMaxFileBytes) {
      throw LibraryPackException(
        'Pack file is over the $kLibraryPackMaxFileBytes-byte limit; '
        'refusing',
      );
    }
    return importPackBytes(await file.readAsBytes(), bundle: bundle);
  }

  /// Imports pack [fileBytes] already in hand (a user-picked file
  /// read by the caller, or a reassembled QR/share code — slice J).
  /// Same fail-closed validation and atomic install as
  /// [importPackFile]; there is deliberately no URL/network import:
  /// TongCut is offline-first with no account or server, so a pack
  /// arrives as a file or a scanned/pasted code the user chose,
  /// never as a fetch the app makes.
  Future<InstalledLibraryPack> importPackBytes(
    Uint8List fileBytes, {
    AssetBundle? bundle,
  }) async {
    final bundled = await loadStarterManifest(bundle: bundle);
    final parsed = parseLibraryPack(
      fileBytes,
      bundledFilterIds: {
        for (final a in bundled.ofKind(packassets.AssetKind.filter))
          a.id.substring('filter-'.length),
      },
      bundledTransitionIds: {
        for (final a in bundled.ofKind(packassets.AssetKind.transition))
          a.id.substring('transition-'.length),
      },
      bundledTextStyleIds: {
        for (final a in bundled.ofKind(packassets.AssetKind.textStyle))
          a.id.substring('text-style-'.length),
      },
    );

    final bundledIds = bundled.assets.map((a) => a.id).toSet();
    for (final asset in parsed.assets) {
      if (bundledIds.contains(asset.id)) {
        throw LibraryPackException(
          'Asset ${asset.id} already exists in the bundled pack; '
          'refusing to shadow it',
        );
      }
    }
    InstalledLibraryPack? existing;
    for (final pack in await listInstalled()) {
      if (pack.packId == parsed.packId) {
        existing = pack;
        continue;
      }
      final otherIds = pack.assets.map((a) => a.id).toSet();
      for (final asset in parsed.assets) {
        if (otherIds.contains(asset.id)) {
          throw LibraryPackException(
            'Asset ${asset.id} already exists in installed pack '
            '"${pack.packId}"; refusing to shadow it',
          );
        }
      }
    }
    if (existing != null) {
      final existingPack = existing;
      final cmp = comparePackVersions(parsed.version, existingPack.version);
      if (cmp < 0) {
        throw LibraryPackException(
          'Pack "${parsed.packId}" version ${parsed.version} is older '
          'than installed ${existingPack.version}; downgrade refused',
        );
      }
      if (cmp == 0) {
        final sameAssets =
            existingPack.assets.length == parsed.assets.length &&
            existingPack.assets.every(
              (a) => parsed.assets.any(
                (b) => b.id == a.id && b.sha256 == a.sha256,
              ),
            );
        if (sameAssets) return existingPack;
        throw LibraryPackException(
          'Pack "${parsed.packId}" version ${parsed.version} is '
          'already installed with different content; version '
          'conflict refused (import a newer version to upgrade)',
        );
      }
    }

    if (!root.existsSync()) root.createSync(recursive: true);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final staging = Directory('${root.path}/.staging-${parsed.packId}-$stamp');
    try {
      staging.createSync(recursive: true);
      for (final asset in parsed.assets) {
        final target = File('${staging.path}/${asset.file}');
        target.parent.createSync(recursive: true);
        await target.writeAsBytes(parsed.bytesByFile[asset.file]!, flush: true);
      }
      final manifestDoc = {
        'format': kLibraryPackFormat,
        'formatVersion': kLibraryPackFormatVersion,
        'packId': parsed.packId,
        'name': parsed.name,
        'version': parsed.version,
        'assets': [
          for (final a in parsed.assets)
            {
              'id': a.id,
              'kind': a.kind.name,
              'name': a.name,
              'file': a.file,
              'sha256': a.sha256,
              'bytes': a.bytes,
              'meta': a.meta,
              'licenceRecord': a.licenceRecord.toJson(),
            },
        ],
      };
      await File('${staging.path}/pack.json')
          .writeAsString('${jsonEncode(manifestDoc)}\n', flush: true);

      final target = _packDir(parsed.packId);
      Directory? backup;
      if (target.existsSync()) {
        backup = Directory('${root.path}/.backup-${parsed.packId}-$stamp');
        target.renameSync(backup.path);
      }
      try {
        staging.renameSync(target.path);
      } on Object {
        if (backup != null && backup.existsSync() && !target.existsSync()) {
          backup.renameSync(target.path);
        }
        rethrow;
      }
      if (backup != null && backup.existsSync()) {
        backup.deleteSync(recursive: true);
      }
    } finally {
      if (staging.existsSync()) staging.deleteSync(recursive: true);
    }
    return _readInstalled(_packDir(parsed.packId));
  }

  /// Imports a pack from share-code [text] (scanned QR lines or a
  /// pasted code, slice J). Reassembly is hash-verified and the
  /// pack then passes the same fail-closed validation as a file
  /// import; no network is involved.
  Future<InstalledLibraryPack> importPackShareCode(
    String text, {
    AssetBundle? bundle,
  }) async {
    final bytes = decodeLibraryPackQr(text.split('\n'));
    return importPackBytes(bytes, bundle: bundle);
  }

  /// Share-code lines for installed pack [packId], so it can be
  /// shown as QR codes / copied to another device offline. Throws
  /// naming the file route when the pack is too large for a code.
  Future<List<String>> exportPackShareCode(String packId) async {
    InstalledLibraryPack? found;
    for (final pack in await listInstalled()) {
      if (pack.packId == packId) found = pack;
    }
    if (found == null) {
      throw LibraryPackException('Pack "$packId" is not installed');
    }
    final pack = found;
    final entries = <({packassets.PackAsset asset, Uint8List bytes})>[];
    for (final asset in pack.assets) {
      entries.add((
        asset: asset,
        bytes: await pack.fileFor(asset).readAsBytes(),
      ));
    }
    return encodeLibraryPackQr(
      encodeLibraryPack(
        packId: pack.packId,
        name: pack.name,
        version: pack.version,
        entries: entries,
      ),
    );
  }

  /// Removes an installed pack. Projects that already used its
  /// assets keep their recorded ids/paths; catalogue entries from
  /// the pack disappear (an export that still needs a removed
  /// sticker/music file refuses by name, as with any missing
  /// asset, instead of silently dropping it).
  Future<void> uninstall(String packId) async {
    if (!_packIdRe.hasMatch(packId)) {
      throw LibraryPackException('Invalid pack id "$packId"');
    }
    final dir = _packDir(packId);
    if (!dir.existsSync()) {
      throw LibraryPackException('Pack "$packId" is not installed');
    }
    dir.deleteSync(recursive: true);
  }
}

/// QR/share-code pack transfer (slice J, tally 8.5).
///
/// URL import is deliberately not offered: TongCut is offline-first
/// (no account, no network, no server), and fetching a pack from a
/// URL would break that rule and add a tracking/availability
/// dependency. Instead a small pack (parameterised presets are
/// kilobytes) travels as chunked share-code lines the user can
/// show as QR codes, paste, or send through any channel they
/// choose; larger packs keep using the user-picked file import.
/// Each line is:
///
/// `TONGCUT-PACK-QR/1 <sha256-of-pack> <index>/<total> <base64url>`
///
/// Reassembly is fail-closed: every chunk must name the same pack
/// hash and total, indices must be complete with no conflicting
/// duplicate, the decoded bytes must hash to the named SHA-256,
/// and the pack then goes through the exact same validation as a
/// file import. Nothing is installed from a partial code.
const String kLibraryPackQrPrefix = 'TONGCUT-PACK-QR/1';

/// Largest pack (decoded bytes) a share code may carry. QR codes
/// hold a few kilobytes each; beyond this the file import is the
/// honest route and the refusal says so.
const int kLibraryPackQrMaxBytes = 256 * 1024;

/// Base64url characters per share-code line (one QR code).
const int kLibraryPackQrChunkChars = 900;

/// Encodes pack [fileBytes] as share-code lines (one per QR code).
/// Throws [LibraryPackException] when the pack is too large for a
/// code; use the `.tongcut-pack.json` file for those.
List<String> encodeLibraryPackQr(Uint8List fileBytes) {
  if (fileBytes.isEmpty) {
    throw LibraryPackException('Pack is empty; nothing to share');
  }
  if (fileBytes.length > kLibraryPackQrMaxBytes) {
    throw LibraryPackException(
      'Pack is ${fileBytes.length} bytes, over the '
      '$kLibraryPackQrMaxBytes-byte share-code limit; '
      'share the .tongcut-pack.json file instead',
    );
  }
  final hash = packassets.sha256Hex(fileBytes);
  final encoded = base64UrlEncode(fileBytes).replaceAll('=', '');
  final total =
      (encoded.length + kLibraryPackQrChunkChars - 1) ~/
      kLibraryPackQrChunkChars;
  return [
    for (var i = 0; i < total; i++)
      '$kLibraryPackQrPrefix $hash ${i + 1}/$total '
          '${encoded.substring(i * kLibraryPackQrChunkChars, (i + 1) * kLibraryPackQrChunkChars > encoded.length ? encoded.length : (i + 1) * kLibraryPackQrChunkChars)}',
  ];
}

/// Reassembles pack bytes from share-code [lines] (any order,
/// blank lines ignored, an identical duplicate line tolerated).
/// Throws [LibraryPackException] naming the exact problem on a
/// malformed, mixed, incomplete or hash-mismatched code.
Uint8List decodeLibraryPackQr(Iterable<String> lines) {
  final pattern = RegExp(
    r'^TONGCUT-PACK-QR/1 ([0-9a-f]{64}) (\d+)/(\d+) ([A-Za-z0-9_-]+)$',
  );
  String? hash;
  int? total;
  final chunks = <int, String>{};
  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final match = pattern.firstMatch(line);
    if (match == null) {
      throw LibraryPackException(
        'Share-code line is not a TongCut pack code: "$line"',
      );
    }
    final lineHash = match.group(1)!;
    final index = int.parse(match.group(2)!);
    final lineTotal = int.parse(match.group(3)!);
    final chunk = match.group(4)!;
    if (lineTotal < 1 || lineTotal > 512 || index < 1 || index > lineTotal) {
      throw LibraryPackException(
        'Share-code chunk $index/$lineTotal is out of range; refusing',
      );
    }
    if (chunk.length > kLibraryPackQrChunkChars) {
      throw LibraryPackException(
        'Share-code chunk $index is over $kLibraryPackQrChunkChars '
        'characters; refusing',
      );
    }
    hash ??= lineHash;
    total ??= lineTotal;
    if (lineHash != hash || lineTotal != total) {
      throw LibraryPackException(
        'Share-code lines mix different packs; refusing',
      );
    }
    final existing = chunks[index];
    if (existing != null && existing != chunk) {
      throw LibraryPackException(
        'Share-code chunk $index appears twice with different '
        'content; refusing',
      );
    }
    chunks[index] = chunk;
  }
  if (hash == null || total == null) {
    throw LibraryPackException('No TongCut pack share code found');
  }
  final missing = [
    for (var i = 1; i <= total; i++)
      if (!chunks.containsKey(i)) i,
  ];
  if (missing.isNotEmpty) {
    throw LibraryPackException(
      'Share code is incomplete: missing chunk(s) '
      '${missing.join(', ')} of $total; nothing installed',
    );
  }
  final encoded = [for (var i = 1; i <= total; i++) chunks[i]!].join();
  final padded = encoded.padRight(
    encoded.length + (4 - encoded.length % 4) % 4,
    '=',
  );
  final Uint8List bytes;
  try {
    bytes = base64Url.decode(padded);
  } on Object {
    throw LibraryPackException('Share code is not valid base64url; refusing');
  }
  if (bytes.length > kLibraryPackQrMaxBytes) {
    throw LibraryPackException(
      'Share-code pack is ${bytes.length} bytes, over the '
      '$kLibraryPackQrMaxBytes-byte limit; refusing',
    );
  }
  final actual = packassets.sha256Hex(bytes);
  if (actual != hash) {
    throw LibraryPackException(
      'Share-code SHA-256 mismatch (code names $hash, '
      'decoded $actual); refusing',
    );
  }
  return bytes;
}

Future<LibraryPackStore> _resolveStore(LibraryPackStore? store) async =>
    store ?? await LibraryPackStore.resolve();

Future<List<({InstalledLibraryPack pack, packassets.PackAsset asset})>>
_installedAssets(LibraryPackStore? store, packassets.AssetKind kind) async {
  final resolved = await _resolveStore(store);
  return [
    for (final pack in await resolved.listInstalled())
      for (final asset in pack.ofKind(kind)) (pack: pack, asset: asset),
  ];
}

Future<String> _installedText(
  InstalledLibraryPack pack,
  packassets.PackAsset asset,
) => pack.fileFor(asset).readAsString();

/// Bundled + installed templates (Templates screen catalogue).
Future<List<packassets.TemplateDef>> loadLibraryTemplates({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadStarterTemplates(bundle: bundle),
  for (final e in await _installedAssets(store, packassets.AssetKind.template))
    parseTemplateJson(await _installedText(e.pack, e.asset)),
];

/// Bundled + installed filter presets (Colour sheet / photo).
Future<List<packassets.FilterPreset>> loadLibraryFilters({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadStarterFilters(bundle: bundle),
  for (final e in await _installedAssets(store, packassets.AssetKind.filter))
    parseFilterJson(await _installedText(e.pack, e.asset)),
];

/// Bundled + installed transition presets (Motion sheet).
Future<List<packassets.TransitionPreset>> loadLibraryTransitions({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadStarterTransitions(bundle: bundle),
  for (final e in await _installedAssets(
    store,
    packassets.AssetKind.transition,
  ))
    parseTransitionJson(await _installedText(e.pack, e.asset)),
];

/// Bundled + installed word stickers (Stickers sheet).
Future<List<packassets.WordSticker>> loadLibraryWordStickers({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadStarterWordStickers(bundle: bundle),
  for (final e in await _installedAssets(store, packassets.AssetKind.sticker))
    if (e.asset.meta['format'] == 'word')
      parseWordStickerJson(await _installedText(e.pack, e.asset)),
];

/// Bundled + installed text styles (Text sheet).
Future<List<packassets.TextStylePreset>> loadLibraryTextStyles({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadStarterTextStyles(bundle: bundle),
  for (final e in await _installedAssets(store, packassets.AssetKind.textStyle))
    parseTextStyleJson(await _installedText(e.pack, e.asset)),
];

/// Bundled + installed music loops (Audio sheet). Installed tracks
/// carry their on-disk [BundledMusicTrack.sourcePath]; installing
/// one re-verifies hash + WAV exactly like a bundled track.
Future<List<BundledMusicTrack>> loadLibraryMusic({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async => [
  ...await loadBundledMusic(bundle: bundle),
  for (final e in await _installedAssets(store, packassets.AssetKind.music))
    BundledMusicTrack.fromPackAsset(
      e.asset,
      sourcePath: e.pack.fileFor(e.asset).path,
    ),
];

/// Bundled + installed sound effects (Audio sheet).
Future<List<BundledSfx>> loadLibrarySfx({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async {
  final installed = [
    for (final e in await _installedAssets(store, packassets.AssetKind.sfx))
      BundledSfx.fromPackAsset(
        e.asset,
        sourcePath: e.pack.fileFor(e.asset).path,
      ),
  ];
  installed.sort((a, b) {
    final byCategory = sfxCategories
        .indexOf(a.category)
        .compareTo(sfxCategories.indexOf(b.category));
    return byCategory != 0 ? byCategory : a.name.compareTo(b.name);
  });
  return [...await loadBundledSfx(bundle: bundle), ...installed];
}

/// Bundled + installed LUTs (Colour sheet). Bundled entries are
/// manifest-driven (slice D; [bundledLuts] is only the display
/// name/order prefix), so new pack LUTs appear with no code edit.
Future<List<BundledLut>> loadLibraryLuts({
  LibraryPackStore? store,
  AssetBundle? bundle,
}) async {
  final manifest = await loadStarterManifest(bundle: bundle);
  final known = {for (final lut in bundledLuts) lut.id: lut};
  final bundled = <BundledLut>[
    for (final lut in bundledLuts)
      if (manifest.byId('lut-${lut.id}') != null) lut,
    for (final asset in manifest.ofKind(packassets.AssetKind.lut))
      if (!known.containsKey(asset.id.substring(4)))
        BundledLut(
          asset.id.substring(4),
          asset.name,
          asset.file.split('/').last,
        ),
  ];
  return [
    ...bundled,
    for (final e in await _installedAssets(store, packassets.AssetKind.lut))
      BundledLut(
        e.asset.id.substring(4),
        e.asset.name,
        e.asset.file.split('/').last,
        sourcePath: e.pack.fileFor(e.asset).path,
      ),
  ];
}

/// Bundled + installed SVG shape-sticker ids (Stickers sheet /
/// photo). Rendering/export resolve installed ids through
/// [loadSvgSticker]'s installed-pack fallback.
Future<List<String>> loadLibraryShapeStickerIds({
  LibraryPackStore? store,
}) async => [
  ...await loadStarterStickerShapeIds(),
  for (final e in await _installedAssets(store, packassets.AssetKind.sticker))
    if (e.asset.meta['format'] == 'svg') e.asset.id.substring(8),
];

/// Bundled + installed animated stickers (Stickers sheet).
Future<List<AnimatedSticker>> loadLibraryAnimatedStickers({
  LibraryPackStore? store,
}) async => [
  ...await loadAnimatedStickers(),
  for (final e in await _installedAssets(store, packassets.AssetKind.sticker))
    if (e.asset.meta['format'] == 'animated')
      parseAnimatedSticker(await _installedText(e.pack, e.asset)),
];
