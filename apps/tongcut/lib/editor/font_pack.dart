import 'dart:io';

import 'package:flutter/services.dart';

/// Bundled OFL font pack for text/caption burn-in (K2).
///
/// The Android FFmpeg build ships libass/freetype/fribidi/harfbuzz
/// with NO fontconfig, so `drawtext` must be given an explicit
/// `fontfile=` and `subtitles` an explicit `fontsdir=`. This pack is
/// that source: OFL-1.1 fonts bundled as Flutter assets (see
/// `assets/fonts/FONT_PACK.md` for provenance, hashes and licence
/// texts), installed into a real directory before export so FFmpeg
/// gets filesystem paths. No CapCut font/asset is included.
///
/// Script detection picks Gurmukhi (Punjabi) / Devanagari (Hindi)
/// fonts automatically when the text contains those codepoints;
/// Latin text uses Noto Sans, titles can opt into Bebas Neue via
/// the clip `fontId` property.
class BundledFont {
  const BundledFont({
    required this.id,
    required this.family,
    required this.assetPath,
    required this.fileName,
    required this.weight,
    required this.script,
  });

  /// Stable id stored in clip properties (`fontId`).
  final String id;

  /// Font family name as recorded inside the TTF (libass FontName).
  final String family;

  /// Flutter asset path.
  final String assetPath;

  /// File name once installed into the fonts directory.
  final String fileName;

  final int weight;

  /// `latin`, `gurmukhi`, `devanagari` or `display`.
  final String script;

  bool get isBold => weight >= 700;
}

/// The whole pack, in catalogue order. Keep in sync with
/// `assets/fonts/FONT_PACK.md` and the pubspec font families.
const List<BundledFont> bundledFonts = [
  BundledFont(
    id: 'noto-sans',
    family: 'Noto Sans',
    assetPath: 'assets/fonts/NotoSans-Regular.ttf',
    fileName: 'NotoSans-Regular.ttf',
    weight: 400,
    script: 'latin',
  ),
  BundledFont(
    id: 'noto-sans-bold',
    family: 'Noto Sans',
    assetPath: 'assets/fonts/NotoSans-Bold.ttf',
    fileName: 'NotoSans-Bold.ttf',
    weight: 700,
    script: 'latin',
  ),
  BundledFont(
    id: 'noto-sans-gurmukhi',
    family: 'Noto Sans Gurmukhi',
    assetPath: 'assets/fonts/NotoSansGurmukhi-Regular.ttf',
    fileName: 'NotoSansGurmukhi-Regular.ttf',
    weight: 400,
    script: 'gurmukhi',
  ),
  BundledFont(
    id: 'noto-sans-gurmukhi-bold',
    family: 'Noto Sans Gurmukhi',
    assetPath: 'assets/fonts/NotoSansGurmukhi-Bold.ttf',
    fileName: 'NotoSansGurmukhi-Bold.ttf',
    weight: 700,
    script: 'gurmukhi',
  ),
  BundledFont(
    id: 'noto-sans-devanagari',
    family: 'Noto Sans Devanagari',
    assetPath: 'assets/fonts/NotoSansDevanagari-Regular.ttf',
    fileName: 'NotoSansDevanagari-Regular.ttf',
    weight: 400,
    script: 'devanagari',
  ),
  BundledFont(
    id: 'noto-sans-devanagari-bold',
    family: 'Noto Sans Devanagari',
    assetPath: 'assets/fonts/NotoSansDevanagari-Bold.ttf',
    fileName: 'NotoSansDevanagari-Bold.ttf',
    weight: 700,
    script: 'devanagari',
  ),
  BundledFont(
    id: 'bebas-neue',
    family: 'Bebas Neue',
    assetPath: 'assets/fonts/BebasNeue-Regular.ttf',
    fileName: 'BebasNeue-Regular.ttf',
    weight: 400,
    script: 'display',
  ),
];

BundledFont? bundledFontById(String id) {
  for (final font in bundledFonts) {
    if (font.id == id) return font;
  }
  return null;
}

/// Script of [text] for font selection: Gurmukhi (U+0A00–U+0A7F)
/// wins over Devanagari (U+0900–U+097F) wins over Latin, so mixed
/// Punjabi/Hindi/English captions still get a font that covers the
/// Indic codepoints (Noto Sans Latin has no Gurmukhi glyphs).
String detectTextScript(String text) {
  var devanagari = false;
  for (final rune in text.runes) {
    if (rune >= 0x0A00 && rune <= 0x0A7F) return 'gurmukhi';
    if (rune >= 0x0900 && rune <= 0x097F) devanagari = true;
  }
  return devanagari ? 'devanagari' : 'latin';
}

/// The bundled font export should use for [text]: explicit [fontId]
/// if it names a pack font, else script-detected, honouring [bold]
/// where the family has a bold cut (Bebas Neue does not).
BundledFont fontForText(String text, {String? fontId, bool bold = false}) {
  if (fontId != null && fontId.isNotEmpty) {
    final named = bundledFontById(fontId);
    if (named != null) {
      if (!bold || named.isBold) return named;
      final boldCut = bundledFontById('${named.id}-bold');
      if (boldCut != null) return boldCut;
      return named;
    }
  }
  final script = detectTextScript(text);
  for (final font in bundledFonts) {
    if (font.script == script && font.isBold == bold) return font;
  }
  // Script family without the requested weight: fall back to any
  // cut of that script, then to the Latin default. Never null.
  for (final font in bundledFonts) {
    if (font.script == script) return font;
  }
  return bundledFonts.first;
}

/// Installs the pack from Flutter assets into [directory] (created
/// if needed) and returns font id -> absolute file path, ready for
/// `planExport(bundledFontPaths: ...)`. Existing files of the right
/// size are kept, so repeat exports do not rewrite the pack. The
/// OFL licence texts are installed alongside the fonts.
Future<Map<String, String>> installBundledFonts(
  String directory, {
  AssetBundle? bundle,
}) async {
  final assets = bundle ?? rootBundle;
  final dir = Directory(directory);
  await dir.create(recursive: true);
  final paths = <String, String>{};
  for (final font in bundledFonts) {
    final target = File('${dir.path}/${font.fileName}');
    final data = await assets.load(font.assetPath);
    if (!target.existsSync() || target.lengthSync() != data.lengthInBytes) {
      await target.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    paths[font.id] = target.path;
  }
  for (final licence in const [
    'NotoSans-OFL.txt',
    'NotoSansGurmukhi-OFL.txt',
    'NotoSansDevanagari-OFL.txt',
    'BebasNeue-OFL.txt',
  ]) {
    final target = File('${dir.path}/licenses/$licence');
    if (!target.existsSync()) {
      await target.parent.create(recursive: true);
      final data = await assets.load('assets/fonts/licenses/$licence');
      await target.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
  }
  return paths;
}
