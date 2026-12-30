/// N4a colour grade wiring: tongcut_colour in the app.
///
/// A clip's grade (adjustment sliders, per-hue HSL, tone curves,
/// optional `.cube` LUT) is stored JSON-safe in the clip property
/// `colourGrade` — exactly the [ColourGradeNode] JSON the render
/// graph carries — so it round-trips the `.tongcut` project format
/// and reaches preview (GPU basic stage / CPU full-grade still) and
/// export (FFmpeg adjustment/HSL/curves/lut3d chain) from the one
/// graph. Identity grades are not stored.
///
/// LUT files: FFmpeg `lut3d` and the CPU preview both need a real
/// file, so bundled starter LUTs and user-imported `.cube` files
/// are validated with [colour.CubeLut.parse] and copied into the
/// app LUT directory before being referenced; the clip stores that
/// installed path + display name. A malformed import is rejected
/// with the parser's line-numbered error and nothing is stored.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart';

import '../home/drafts_directory.dart';

/// Clip property key carrying the grade JSON.
const String colourGradeProperty = 'colourGrade';

/// Grade stored on [clip], identity when absent. Throws
/// [FormatException] on unreadable data — callers decide whether to
/// surface it (export) or fail closed to identity with a status
/// note (editor), never silently pretend the grade applied.
ColourGradeNode colourGradeForClip(core.Clip? clip) {
  final raw = clip?.properties[colourGradeProperty];
  if (raw == null) return ColourGradeNode();
  if (raw is Map) {
    return ColourGradeNode.fromJson(
      raw.map((k, v) => MapEntry(k.toString(), v)),
    );
  }
  throw FormatException(
    'clip colourGrade property must be an object, got ${raw.runtimeType}',
  );
}

/// One bundled own starter LUT (K4 pack, byte-identical copies in
/// `assets/starter/luts/`, drift-checked by test).
class BundledLut {
  const BundledLut(this.id, this.name, this.fileName, {this.sourcePath});

  final String id;
  final String name;
  final String fileName;

  /// On-disk `.cube` path for a LUT from an installed library pack
  /// (slice 16); null for a bundled starter-pack LUT.
  final String? sourcePath;

  String get assetPath => 'assets/starter/luts/$fileName';
}

const bundledLuts = <BundledLut>[
  BundledLut('matte-lemon', 'Matte Lemon', 'lut-matte-lemon.cube'),
  BundledLut('cool', 'Cool', 'lut-cool.cube'),
  BundledLut('faded', 'Faded', 'lut-faded.cube'),
  BundledLut('mono', 'Mono', 'lut-mono.cube'),
  BundledLut('alpine', 'Alpine', 'lut-alpine.cube'),
  BundledLut('contrast', 'Contrast', 'lut-contrast.cube'),
  BundledLut('desert', 'Desert', 'lut-desert.cube'),
  BundledLut('forest', 'Forest', 'lut-forest.cube'),
  BundledLut('golden', 'Golden', 'lut-golden.cube'),
  BundledLut('neon-city', 'Neon City', 'lut-neon-city.cube'),
  BundledLut('pastel', 'Pastel', 'lut-pastel.cube'),
  BundledLut('sepia', 'Sepia', 'lut-sepia.cube'),
];

/// Directory LUT files are installed into: `luts/` beside the
/// drafts directory (app-support on mobile, `~/.tongcut/` on
/// desktop), created on demand.
Future<Directory> resolveLutsDirectory({
  Future<Directory> Function()? draftsDirectory,
}) async {
  final drafts = await (draftsDirectory?.call() ?? resolveDraftsDirectory());
  final dir = Directory('${drafts.parent.path}/luts');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// A validated, installed LUT ready to reference from a grade.
class InstalledLut {
  const InstalledLut({
    required this.path,
    required this.name,
    required this.lut,
  });

  final String path;
  final String name;
  final colour.CubeLut lut;
}

String _safeFileName(String name) {
  final base = name.split(RegExp(r'[/\\]')).last.trim();
  final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
  return safe.isEmpty ? 'imported.cube' : safe;
}

/// Installs bundled LUT [bundled] into [lutsDirectory] (validated
/// first; rewritten only when missing/size differs, like fonts).
Future<InstalledLut> installBundledLut(
  BundledLut bundled, {
  required Directory lutsDirectory,
  AssetBundle? bundle,
}) async {
  final Uint8List bytes;
  if (bundled.sourcePath != null) {
    // Installed library-pack LUT: already hash-verified at pack
    // install; re-validate the cube before referencing it.
    bytes = await File(bundled.sourcePath!).readAsBytes();
  } else {
    final assets = bundle ?? rootBundle;
    final data = await assets.load(bundled.assetPath);
    bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
  final lut = colour.CubeLut.parse(utf8.decode(bytes));
  if (!lutsDirectory.existsSync()) {
    lutsDirectory.createSync(recursive: true);
  }
  final target = File('${lutsDirectory.path}/${bundled.fileName}');
  if (!target.existsSync() || target.lengthSync() != bytes.length) {
    await target.writeAsBytes(bytes, flush: true);
  }
  return InstalledLut(path: target.path, name: bundled.name, lut: lut);
}

/// Validates the `.cube` file at [sourcePath] and copies it into
/// [lutsDirectory] under a content-stable name, so the project
/// keeps working if the original moves. Throws [FormatException]
/// (parser message, with line number) or [FileSystemException];
/// on failure nothing is installed or stored.
Future<InstalledLut> importLutFile(
  String sourcePath, {
  required Directory lutsDirectory,
}) async {
  final source = File(sourcePath.trim());
  if (!source.existsSync()) {
    throw FileSystemException('LUT file not found', sourcePath);
  }
  final bytes = await source.readAsBytes();
  // Cap imports at a sane size: a 64^3 .cube is ~5 MB of text.
  if (bytes.length > 16 * 1024 * 1024) {
    throw const FormatException('LUT file is larger than 16 MB; refusing');
  }
  final text = utf8.decode(bytes);
  final lut = colour.CubeLut.parse(text);
  final name = lut.title?.trim().isNotEmpty == true
      ? lut.title!.trim()
      : _safeFileName(sourcePath)
            .replaceAll(RegExp(r'\.cube$', caseSensitive: false), '');
  // FNV-1a over the bytes: same content installs to the same path.
  var hash = 0xcbf29ce484222325;
  for (final byte in bytes) {
    hash ^= byte;
    hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  final hi = (hash >> 32) & 0xFFFFFFFF;
  final lo = hash & 0xFFFFFFFF;
  final stem =
      '${hi.toRadixString(16).padLeft(8, '0')}'
      '${lo.toRadixString(16).padLeft(8, '0')}';
  final target = File(
    '${lutsDirectory.path}/imported-$stem-${_safeFileName(sourcePath)}',
  );
  if (!target.existsSync() || target.lengthSync() != bytes.length) {
    await target.writeAsBytes(bytes, flush: true);
  }
  return InstalledLut(path: target.path, name: name, lut: lut);
}

/// Reads + parses the LUT a grade references, for CPU preview.
/// Returns null when the grade has no LUT or the file is
/// missing/unreadable (preview then says so instead of showing an
/// ungraded frame as the result).
Future<colour.CubeLut?> loadGradeLut(ColourGradeNode grade) async {
  if (!grade.hasLut) return null;
  try {
    final text = await File(grade.lutPath!).readAsString();
    return colour.CubeLut.parse(text);
  } on Object {
    return null;
  }
}

/// Maps an own-pack filter preset onto the shared colour grade so
/// it applies in preview and export from the one render graph.
///
/// Documented approximation, not a second filter engine: saturation
/// and gamma map directly (gamma via exposure stops), the RGB
/// midtone shifts map to temperature (red-vs-blue) and tint
/// (magenta-vs-green); the preset's hue rotation has no grade
/// slider and is approximated by that temperature/tint pair, which
/// the Filters sheet labels. The exact pack chain remains
/// [assets.FilterPreset.ffmpegFilter] for pack tooling/photo use.
ColourGradeNode gradeForPackFilter(assets.FilterPreset preset) {
  double clampSlider(double v) => v.clamp(-100, 100).toDouble();
  return ColourGradeNode(
    adjustment: colour.ColourAdjustment(
      saturation: clampSlider((preset.saturation - 1) * 100),
      exposure: clampSlider((1 - preset.gamma) * 50),
      temperature: clampSlider((preset.redShift - preset.blueShift) * 220),
      tint: clampSlider(
        ((preset.redShift + preset.blueShift) / 2 - preset.greenShift) * 220,
      ),
    ),
  );
}
