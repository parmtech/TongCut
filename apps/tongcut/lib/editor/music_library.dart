import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../home/drafts_directory.dart';
import '../home/template_catalog.dart' show loadStarterManifest;

/// Bundled own music library (music browser/bundling slice).
///
/// The 144 loops (pack 1.7.0) are TongCut's own generated assets from
/// the starter pack (generated in-house by `generate_assets.py`, MIT
/// licence record per track in the pack manifest — no third-party
/// music): 48 bundled WAV loops plus 96 parameterised definitions
/// (`music/<id>.json`, slice J) synthesised to WAV on install by
/// [assets.MusicLoopPreset], so the library scales without bundling
/// a WAV binary per loop. Bundled copies are byte-identical in the
/// app (`assets/starter/music/`, drift-checked by
/// test/asset_pack_test.dart); the Audio sheet browser preview-plays
/// a loop and adds it to the timeline.
///
/// A track is only offered when its manifest licence record is
/// complete and allows redistribution in the app + use in user
/// exports; installing a track verifies the bundled bytes against
/// the manifest SHA-256/size and the WAV header against the
/// manifest metadata, failing closed on any mismatch.
class BundledMusicTrack {
  const BundledMusicTrack({
    required this.id,
    required this.name,
    required this.fileName,
    required this.bpm,
    required this.seconds,
    required this.sampleRate,
    required this.channels,
    required this.sha256,
    required this.bytes,
    required this.licence,
    required this.creator,
    this.mood = '',
    this.beatsPerBar = 4,
    this.beatIntervalSeconds = 0,
    this.sourcePath,
    this.isParameterised = false,
  });

  /// Manifest asset id, e.g. `music-matte-morning`.
  final String id;
  final String name;

  /// Pack file name: `matte-morning.wav` for a WAV loop,
  /// `sunrise-pop-c.json` for a parameterised definition (the
  /// installed file is always `<id>.wav`; see [installedFileName]).
  final String fileName;
  final int bpm;
  final double seconds;
  final int sampleRate;
  final int channels;
  final String sha256;
  final int bytes;

  /// Licence name from the manifest record (`MIT`).
  final String licence;

  /// Creator/rights holder from the manifest record.
  final String creator;

  /// Mood/category from the manifest (`calm`, `energetic`, ...);
  /// empty for the original starter loops.
  final String mood;

  /// Beat metadata: beats per bar (4/4 for own loops) and the
  /// seconds between beats at [bpm] (0 = derive from bpm).
  final int beatsPerBar;
  final double beatIntervalSeconds;

  /// On-disk WAV path for a track from an installed library pack
  /// (slice 16); null for a bundled starter-pack track.
  final String? sourcePath;

  /// True when the pack asset is a parameterised definition
  /// synthesised to WAV on install (slice J), false for a bundled
  /// or pack-supplied WAV file.
  final bool isParameterised;

  String get assetPath => 'assets/starter/music/$fileName';

  /// Installed WAV file name (parameterised definitions install
  /// under their loop id, never as JSON).
  String get installedFileName => isParameterised
      ? '${fileName.substring(0, fileName.length - 5)}.wav'
      : fileName;

  /// Size of the installed WAV in bytes. For a WAV loop this is
  /// [bytes]; for a parameterised definition [bytes] is the small
  /// JSON definition and the synthesised WAV is this size.
  int get installedBytes => isParameterised
      ? 44 + (seconds * sampleRate).round() * channels * 2
      : bytes;
  Duration get duration => Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );

  /// Builds a track from its manifest entry, refusing (throwing)
  /// when the licence record is incomplete or the metadata is not
  /// a usable generated loop.
  factory BundledMusicTrack.fromPackAsset(
    assets.PackAsset asset, {
    String? sourcePath,
  }) {
    if (asset.kind != assets.AssetKind.music) {
      throw FormatException('${asset.id} is not a music asset');
    }
    final problems = asset.licenceRecord.problems(asset.id);
    if (problems.isNotEmpty) {
      throw FormatException(
        'Music licence record not shippable: ${problems.join('; ')}',
      );
    }
    final fileName = asset.file.split('/').last;
    final isParameterised = asset.meta['format'] == 'parameterised';
    if (!asset.file.startsWith('music/') ||
        !(isParameterised
            ? fileName.endsWith('.json')
            : fileName.endsWith('.wav'))) {
      throw FormatException('${asset.id}: unexpected music file ${asset.file}');
    }
    if (!isParameterised &&
        asset.meta['format'] != null &&
        asset.meta['format'] != 'wav') {
      throw FormatException(
        '${asset.id}: unknown music format "${asset.meta['format']}"',
      );
    }
    double metaNum(String key) {
      final value = asset.meta[key];
      if (value is num && value > 0) return value.toDouble();
      throw FormatException('${asset.id}: meta.$key missing/invalid');
    }

    return BundledMusicTrack(
      id: asset.id,
      name: asset.name,
      fileName: fileName,
      bpm: metaNum('bpm').round(),
      seconds: metaNum('seconds'),
      sampleRate: metaNum('sampleRate').round(),
      channels: metaNum('channels').round(),
      sha256: asset.sha256,
      bytes: asset.bytes,
      licence: asset.licenceRecord.licence,
      creator: asset.licenceRecord.creator,
      mood: asset.meta['mood'] is String ? asset.meta['mood'] as String : '',
      beatsPerBar: asset.meta['beatsPerBar'] is num
          ? (asset.meta['beatsPerBar'] as num).round()
          : 4,
      beatIntervalSeconds: asset.meta['beatIntervalSeconds'] is num
          ? (asset.meta['beatIntervalSeconds'] as num).toDouble()
          : 60.0 / metaNum('bpm'),
      sourcePath: sourcePath,
      isParameterised: isParameterised,
    );
  }
}

/// Loads the bundled own music catalogue from the licence manifest
/// (validated as a whole by [loadStarterManifest] first).
Future<List<BundledMusicTrack>> loadBundledMusic({AssetBundle? bundle}) async {
  final manifest = await loadStarterManifest(bundle: bundle);
  final tracks = [
    for (final asset in manifest.ofKind(assets.AssetKind.music))
      BundledMusicTrack.fromPackAsset(asset),
  ];
  if (tracks.isEmpty) {
    throw const FormatException('Bundled pack has no music loops');
  }
  return tracks;
}

/// Directory installed music files live in: `music/` beside the
/// drafts directory (app-support on mobile, `~/.tongcut/` on
/// desktop), created on demand — same rule as bundled LUTs/fonts.
Future<Directory> resolveMusicDirectory({
  Future<Directory> Function()? draftsDirectory,
}) async {
  final drafts = await (draftsDirectory?.call() ?? resolveDraftsDirectory());
  final dir = Directory('${drafts.parent.path}/music');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// A verified, installed music file ready for preview/export.
class InstalledMusic {
  const InstalledMusic({required this.track, required this.path});
  final BundledMusicTrack track;
  final String path;
}

/// Verifies WAV [bytes] for [track]: RIFF/WAVE header, PCM fmt
/// chunk matching the manifest sample rate/channels, and a data
/// chunk whose length matches the manifest duration (16-bit PCM).
/// Throws [FormatException] on any mismatch.
void verifyMusicWav(BundledMusicTrack track, Uint8List bytes) {
  String tag(int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));
  if (bytes.length < 44 || tag(0) != 'RIFF' || tag(8) != 'WAVE') {
    throw FormatException('${track.id}: not a RIFF/WAVE file');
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
      throw FormatException('${track.id}: truncated $chunk chunk');
    }
    if (chunk == 'fmt ') {
      final audioFormat = view.getUint16(body, Endian.little);
      if (audioFormat != 1) {
        throw FormatException(
          '${track.id}: WAV is not PCM (format $audioFormat)',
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
  if (sampleRate != track.sampleRate || channels != track.channels) {
    throw FormatException(
      '${track.id}: WAV $sampleRate Hz/$channels ch does not match '
      'manifest ${track.sampleRate} Hz/${track.channels} ch',
    );
  }
  if (bitsPerSample != 16 || dataBytes == null) {
    throw FormatException('${track.id}: expected 16-bit PCM with a data chunk');
  }
  final expected = (track.seconds * track.sampleRate * track.channels * 2)
      .round();
  if ((dataBytes - expected).abs() >
      track.sampleRate * track.channels * 2 ~/ 10) {
    throw FormatException(
      '${track.id}: WAV data $dataBytes bytes does not match '
      '${track.seconds}s at ${track.sampleRate} Hz',
    );
  }
}

/// Installs bundled [track] into [musicDirectory]: loads the asset,
/// verifies size + SHA-256 against the licence manifest and the WAV
/// header, then writes the file (rewritten only when missing or
/// different, like LUTs/fonts). Throws on any verification failure —
/// an unverified track is never previewed or added.
Future<InstalledMusic> installBundledMusic(
  BundledMusicTrack track, {
  required Directory musicDirectory,
  AssetBundle? bundle,
}) async {
  final Uint8List packBytes;
  if (track.sourcePath != null) {
    // Installed library-pack track: re-verify size/hash below
    // against its pack manifest record before preview/export.
    packBytes = await File(track.sourcePath!).readAsBytes();
  } else {
    final assetBundle = bundle ?? rootBundle;
    final data = await assetBundle.load(track.assetPath);
    packBytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
  if (packBytes.length != track.bytes) {
    throw FormatException(
      '${track.id}: bundled size ${packBytes.length} != manifest ${track.bytes}',
    );
  }
  final hash = assets.sha256Hex(packBytes);
  if (hash != track.sha256) {
    throw FormatException(
      '${track.id}: bundled SHA-256 does not match manifest',
    );
  }
  final Uint8List bytes;
  if (track.isParameterised) {
    // Parameterised definition (slice J): parse fail-closed, check
    // it agrees with the manifest metadata, then synthesise the
    // WAV that preview/export actually play. An unverified or
    // inconsistent definition is never synthesised.
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(packBytes));
    } on Object catch (e) {
      throw FormatException('${track.id}: definition is not JSON ($e)');
    }
    if (decoded is! Map) {
      throw FormatException('${track.id}: definition is not a JSON object');
    }
    final preset = assets.MusicLoopPreset.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
    if ('music-${preset.id}' != track.id ||
        preset.bpm != track.bpm ||
        preset.mood != track.mood ||
        preset.seconds != track.seconds ||
        preset.sampleRate != track.sampleRate ||
        preset.channels != track.channels) {
      throw FormatException(
        '${track.id}: definition does not match its manifest record',
      );
    }
    bytes = preset.synthesizeWav();
  } else {
    bytes = packBytes;
  }
  verifyMusicWav(track, bytes);
  if (!musicDirectory.existsSync()) {
    musicDirectory.createSync(recursive: true);
  }
  final target = File('${musicDirectory.path}/${track.installedFileName}');
  if (!target.existsSync() ||
      target.lengthSync() != bytes.length ||
      assets.sha256Hex(target.readAsBytesSync()) != assets.sha256Hex(bytes)) {
    await target.writeAsBytes(bytes, flush: true);
  }
  return InstalledMusic(track: track, path: target.path);
}

/// The probed-media record for an installed bundled track, so it
/// enters the media bin / project media exactly like imported audio
/// (preview mix + export read the installed file path).
media.ProbedMediaAsset probedMusicAsset(
  BundledMusicTrack track, {
  required String id,
  required String path,
  DateTime? importedAt,
}) {
  return media.ProbedMediaAsset(
    id: id,
    uri: path,
    displayName: track.name,
    probe: media.MediaProbe(
      kind: media.MediaKind.audio,
      containerFormat: 'wav',
      duration: track.duration,
      sizeBytes: track.installedBytes,
      audio: media.AudioStreamInfo(
        index: 0,
        codec: 'pcm_s16le',
        sampleRate: track.sampleRate,
        channels: track.channels,
        channelLayout: track.channels == 1 ? 'mono' : null,
        title: track.name,
      ),
    ),
    fingerprint: media.SourceFingerprint(
      sizeBytes: track.installedBytes,
      contentHash: 'sha256:${track.sha256}',
    ),
    importedAt: importedAt,
  );
}
