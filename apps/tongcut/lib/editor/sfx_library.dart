import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../home/drafts_directory.dart';
import '../home/template_catalog.dart' show loadStarterManifest;

/// Bundled own sound-effects library (audio slice 3, tally 6.3).
///
/// The 48 effects (pack 1.4.0) are TongCut's own synthesised assets
/// from the starter pack (canonical `assets/starter/sfx/*.wav`,
/// generated in-house by `generate_assets.py` — seeded noise +
/// sine glides + one-pole filters, no samples and no third-party
/// audio; MIT licence record per effect in the pack manifest).
/// Byte-identical copies are bundled in the app
/// (`assets/starter/sfx/`, drift-checked by
/// test/asset_pack_test.dart) and wired into the Audio sheet:
/// filter by category, preview-play, add at the playhead as an
/// ordinary audio clip, so preview mix and export read the same
/// installed file (preview = export).
///
/// An effect is only offered when its manifest licence record is
/// complete and allows redistribution in the app + use in user
/// exports; installing verifies size + SHA-256 + the WAV header
/// against the manifest, failing closed on any mismatch — the
/// same rule as the own music library.
class BundledSfx {
  const BundledSfx({
    required this.id,
    required this.name,
    required this.category,
    required this.fileName,
    required this.seconds,
    required this.sampleRate,
    required this.channels,
    required this.sha256,
    required this.bytes,
    required this.licence,
    required this.creator,
    this.sourcePath,
  });

  /// Manifest asset id, e.g. `sfx-whoosh-up`.
  final String id;
  final String name;

  /// Browser category: transition / ui / impact / nature / fun.
  final String category;

  /// Bundled file name, e.g. `whoosh-up.wav`.
  final String fileName;
  final double seconds;
  final int sampleRate;
  final int channels;
  final String sha256;
  final int bytes;

  /// Licence name from the manifest record (`MIT`).
  final String licence;

  /// Creator/rights holder from the manifest record.
  final String creator;

  /// On-disk WAV path for an effect from an installed library pack
  /// (slice 16); null for a bundled starter-pack effect.
  final String? sourcePath;

  String get assetPath => 'assets/starter/sfx/$fileName';
  Duration get duration => Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );

  /// Builds an effect from its manifest entry, refusing
  /// (throwing) when the licence record is incomplete or the
  /// metadata is not a usable generated effect.
  factory BundledSfx.fromPackAsset(
    assets.PackAsset asset, {
    String? sourcePath,
  }) {
    if (asset.kind != assets.AssetKind.sfx) {
      throw FormatException('${asset.id} is not an sfx asset');
    }
    final problems = asset.licenceRecord.problems(asset.id);
    if (problems.isNotEmpty) {
      throw FormatException(
        'SFX licence record not shippable: ${problems.join('; ')}',
      );
    }
    final fileName = asset.file.split('/').last;
    if (!asset.file.startsWith('sfx/') || !fileName.endsWith('.wav')) {
      throw FormatException('${asset.id}: unexpected sfx file ${asset.file}');
    }
    double metaNum(String key) {
      final value = asset.meta[key];
      if (value is num && value > 0) return value.toDouble();
      throw FormatException('${asset.id}: meta.$key missing/invalid');
    }

    final category = asset.meta['category'];
    if (category is! String || category.isEmpty) {
      throw FormatException('${asset.id}: meta.category missing');
    }
    return BundledSfx(
      id: asset.id,
      name: asset.name,
      category: category,
      fileName: fileName,
      seconds: metaNum('seconds'),
      sampleRate: metaNum('sampleRate').round(),
      channels: metaNum('channels').round(),
      sha256: asset.sha256,
      bytes: asset.bytes,
      licence: asset.licenceRecord.licence,
      creator: asset.licenceRecord.creator,
      sourcePath: sourcePath,
    );
  }
}

/// Categories in browser order.
const sfxCategories = ['transition', 'ui', 'impact', 'nature', 'fun'];

/// Loads the bundled own SFX catalogue from the licence manifest
/// (validated as a whole by [loadStarterManifest] first), sorted
/// by category order then name.
Future<List<BundledSfx>> loadBundledSfx({AssetBundle? bundle}) async {
  final manifest = await loadStarterManifest(bundle: bundle);
  final effects = [
    for (final asset in manifest.ofKind(assets.AssetKind.sfx))
      BundledSfx.fromPackAsset(asset),
  ];
  if (effects.isEmpty) {
    throw const FormatException('Bundled pack has no sound effects');
  }
  effects.sort((a, b) {
    final byCategory = sfxCategories
        .indexOf(a.category)
        .compareTo(sfxCategories.indexOf(b.category));
    return byCategory != 0 ? byCategory : a.name.compareTo(b.name);
  });
  return effects;
}

/// Directory installed SFX files live in: `sfx/` beside the
/// drafts directory (same rule as music/LUTs/fonts).
Future<Directory> resolveSfxDirectory({
  Future<Directory> Function()? draftsDirectory,
}) async {
  final drafts = await (draftsDirectory?.call() ?? resolveDraftsDirectory());
  final dir = Directory('${drafts.parent.path}/sfx');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// A verified, installed SFX file ready for preview/export.
class InstalledSfx {
  const InstalledSfx({required this.sfx, required this.path});
  final BundledSfx sfx;
  final String path;
}

/// Verifies WAV [bytes] for [sfx]: RIFF/WAVE header, PCM fmt
/// chunk matching the manifest sample rate/channels, and a data
/// chunk whose length matches the manifest duration (16-bit PCM).
/// Throws [FormatException] on any mismatch.
void verifySfxWav(BundledSfx sfx, Uint8List bytes) {
  String tag(int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));
  if (bytes.length < 44 || tag(0) != 'RIFF' || tag(8) != 'WAVE') {
    throw FormatException('${sfx.id}: not a RIFF/WAVE file');
  }
  final view = ByteData.sublistView(bytes);
  var offset = 12;
  int? sampleRate;
  int? channels;
  int? bitsPerSample;
  int? dataBytes;
  while (offset + 8 <= bytes.length) {
    final chunk = tag(offset);
    final size = view.getUint32(offset + 4, Endian.little);
    final body = offset + 8;
    if (body + size > bytes.length) {
      throw FormatException('${sfx.id}: truncated $chunk chunk');
    }
    if (chunk == 'fmt ') {
      final audioFormat = view.getUint16(body, Endian.little);
      if (audioFormat != 1) {
        throw FormatException(
          '${sfx.id}: WAV is not PCM (format $audioFormat)',
        );
      }
      channels = view.getUint16(body + 2, Endian.little);
      sampleRate = view.getUint32(body + 4, Endian.little);
      bitsPerSample = view.getUint16(body + 14, Endian.little);
    } else if (chunk == 'data') {
      dataBytes = size;
    }
    offset = body + size + (size.isOdd ? 1 : 0);
  }
  if (sampleRate != sfx.sampleRate || channels != sfx.channels) {
    throw FormatException(
      '${sfx.id}: WAV $sampleRate Hz/$channels ch does not match '
      'manifest ${sfx.sampleRate} Hz/${sfx.channels} ch',
    );
  }
  if (bitsPerSample != 16 || dataBytes == null) {
    throw FormatException('${sfx.id}: expected 16-bit PCM with a data chunk');
  }
  final expected = (sfx.seconds * sfx.sampleRate * sfx.channels * 2).round();
  if ((dataBytes - expected).abs() > sfx.sampleRate * sfx.channels * 2 ~/ 10) {
    throw FormatException(
      '${sfx.id}: WAV data $dataBytes bytes does not match '
      '${sfx.seconds}s at ${sfx.sampleRate} Hz',
    );
  }
}

/// Installs bundled [sfx] into [sfxDirectory]: loads the asset,
/// verifies size + SHA-256 against the licence manifest and the
/// WAV header, then writes the file (rewritten only when missing
/// or different). Throws on any verification failure — an
/// unverified effect is never previewed or added.
Future<InstalledSfx> installBundledSfx(
  BundledSfx sfx, {
  required Directory sfxDirectory,
  AssetBundle? bundle,
}) async {
  final Uint8List bytes;
  if (sfx.sourcePath != null) {
    bytes = await File(sfx.sourcePath!).readAsBytes();
  } else {
    final assetBundle = bundle ?? rootBundle;
    final data = await assetBundle.load(sfx.assetPath);
    bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
  if (bytes.length != sfx.bytes) {
    throw FormatException(
      '${sfx.id}: bundled size ${bytes.length} != manifest ${sfx.bytes}',
    );
  }
  final hash = assets.sha256Hex(bytes);
  if (hash != sfx.sha256) {
    throw FormatException('${sfx.id}: bundled SHA-256 does not match manifest');
  }
  verifySfxWav(sfx, bytes);
  if (!sfxDirectory.existsSync()) {
    sfxDirectory.createSync(recursive: true);
  }
  final target = File('${sfxDirectory.path}/${sfx.fileName}');
  if (!target.existsSync() ||
      target.lengthSync() != bytes.length ||
      assets.sha256Hex(target.readAsBytesSync()) != sfx.sha256) {
    await target.writeAsBytes(bytes, flush: true);
  }
  return InstalledSfx(sfx: sfx, path: target.path);
}

/// The probed-media record for an installed bundled effect, so it
/// enters the media bin / project media exactly like imported
/// audio (preview mix + export read the installed file path).
media.ProbedMediaAsset probedSfxAsset(
  BundledSfx sfx, {
  required String id,
  required String path,
  DateTime? importedAt,
}) {
  return media.ProbedMediaAsset(
    id: id,
    uri: path,
    displayName: sfx.name,
    probe: media.MediaProbe(
      kind: media.MediaKind.audio,
      containerFormat: 'wav',
      duration: sfx.duration,
      sizeBytes: sfx.bytes,
      audio: media.AudioStreamInfo(
        index: 0,
        codec: 'pcm_s16le',
        sampleRate: sfx.sampleRate,
        channels: sfx.channels,
        channelLayout: sfx.channels == 1 ? 'mono' : null,
        title: sfx.name,
      ),
    ),
    fingerprint: media.SourceFingerprint(
      sizeBytes: sfx.bytes,
      contentHash: 'sha256:${sfx.sha256}',
    ),
    importedAt: importedAt,
  );
}
