import 'project.dart';

/// Media link/copy health, missing-media detection and relink
/// validation (slice 11, blueprint rows 1.5).
///
/// Pure logic: the app layer stats/hashes/probes real files and
/// hands the facts in; core decides what they mean. Rules:
///
/// - A linked asset whose file is gone is *missing*; a copied
///   asset whose app-private copy is gone is equally missing
///   (the original may still exist — relink can point at it).
/// - A present file whose recorded identity (size / mtime /
///   hash) no longer matches is *changed*: usable only after the
///   user accepts it or relinks — never silently the same media.
/// - Relink refuses a different media kind and a replacement too
///   short for the clips that use it; duration/dimension/hash
///   differences are warnings the user must accept explicitly.
/// - Folder relink matches by content hash first, then
///   name+size, then unique name. Ambiguous matches are never
///   guessed.

/// Observed state of one media asset's file.
enum MediaAvailability {
  /// File present and identity (where recorded) matches.
  present,

  /// File present but recorded identity differs.
  changed,

  /// Asset recorded in the project, file not found.
  missingFile,

  /// Clips reference a media id with no asset record at all.
  missingReference,
}

/// File facts observed by the platform layer for one asset.
class MediaFileObservation {
  const MediaFileObservation({
    required this.exists,
    this.fileSizeBytes,
    this.fileModifiedAt,
    this.contentHash,
  });

  const MediaFileObservation.missing() : this(exists: false);

  final bool exists;
  final int? fileSizeBytes;
  final DateTime? fileModifiedAt;

  /// Same scheme-prefixed hash shape as [MediaAsset.contentHash].
  final String? contentHash;
}

/// Health verdict for one asset (or one dangling media id).
class MediaHealth {
  const MediaHealth({
    required this.mediaId,
    required this.availability,
    required this.detail,
    this.asset,
    this.clipLabels = const [],
  });

  final String mediaId;
  final MediaAvailability availability;

  /// Human-readable reason, safe to show verbatim.
  final String detail;

  /// The asset record, null for [MediaAvailability.missingReference].
  final MediaAsset? asset;

  /// Labels of clips that use this media.
  final List<String> clipLabels;

  bool get isMissing =>
      availability == MediaAvailability.missingFile ||
      availability == MediaAvailability.missingReference;

  /// One-line label for lists/dialogs.
  String get label {
    final name = asset?.displayName;
    final shown = (name == null || name.isEmpty) ? mediaId : name;
    return switch (availability) {
      MediaAvailability.present => '$shown — present',
      MediaAvailability.changed => '$shown — changed on disk',
      MediaAvailability.missingFile =>
        '$shown — missing (${asset!.mode.name}: ${asset!.uri})',
      MediaAvailability.missingReference =>
        '$shown — missing (no media record; used by '
            '${clipLabels.isEmpty ? 'clips' : clipLabels.join(', ')})',
    };
  }
}

bool _sameHashScheme(String a, String b) {
  String scheme(String h) {
    final i = h.lastIndexOf(':');
    return i < 0 ? '' : h.substring(0, i);
  }

  return scheme(a) == scheme(b);
}

/// Judges one asset against what the platform layer observed.
MediaHealth evaluateMediaHealth(
  MediaAsset asset,
  MediaFileObservation observed, {
  List<String> clipLabels = const [],
}) {
  if (!observed.exists) {
    return MediaHealth(
      mediaId: asset.id,
      asset: asset,
      availability: MediaAvailability.missingFile,
      clipLabels: clipLabels,
      detail: asset.mode == MediaReferenceMode.copied
          ? 'The copied file is gone (${asset.uri}). '
                '${asset.originalUri == null ? 'Relink it to a replacement file.' : 'The original was ${asset.originalUri}; relink to it or a replacement.'}'
          : 'The linked file is gone (${asset.uri}). '
                'Relink it to its new location or a replacement.',
    );
  }
  final differences = <String>[];
  if (asset.fileSizeBytes != null &&
      observed.fileSizeBytes != null &&
      asset.fileSizeBytes != observed.fileSizeBytes) {
    differences.add(
      'size ${asset.fileSizeBytes} → ${observed.fileSizeBytes} bytes',
    );
  }
  if (asset.contentHash != null &&
      observed.contentHash != null &&
      _sameHashScheme(asset.contentHash!, observed.contentHash!) &&
      asset.contentHash != observed.contentHash) {
    differences.add('content hash differs');
  } else if (differences.isEmpty &&
      asset.fileModifiedAt != null &&
      observed.fileModifiedAt != null &&
      asset.fileModifiedAt!.toUtc() != observed.fileModifiedAt!.toUtc() &&
      asset.contentHash == null) {
    // mtime alone (no hash recorded) is weak evidence: a touch
    // changes it without changing media. Report, don't block.
    differences.add('modified time differs (contents not hashed)');
  }
  if (differences.isNotEmpty) {
    return MediaHealth(
      mediaId: asset.id,
      asset: asset,
      availability: MediaAvailability.changed,
      clipLabels: clipLabels,
      detail:
          'File at ${asset.uri} changed since import: '
          '${differences.join('; ')}. Accept the changed file or '
          'relink to the original media.',
    );
  }
  return MediaHealth(
    mediaId: asset.id,
    asset: asset,
    availability: MediaAvailability.present,
    clipLabels: clipLabels,
    detail: 'Present at ${asset.uri} (${asset.mode.name}).',
  );
}

/// Health of every asset in [project] plus dangling clip media
/// references. [observe] supplies file facts per asset; assets
/// the caller cannot observe should return
/// [MediaFileObservation.missing] only when the file is truly
/// absent — unknown must not be reported as missing.
List<MediaHealth> projectMediaHealth(
  Project project,
  MediaFileObservation Function(MediaAsset asset) observe,
) {
  final labelsByMedia = <String, List<String>>{};
  for (final track in project.timeline.tracks) {
    for (final clip in track.clips) {
      if (clip.mediaId != null) {
        labelsByMedia
            .putIfAbsent(clip.mediaId!, () => [])
            .add(clip.label.isEmpty ? clip.id : clip.label);
      }
    }
  }
  return [
    for (final asset in project.mediaAssets)
      evaluateMediaHealth(
        asset,
        observe(asset),
        clipLabels: labelsByMedia[asset.id] ?? const [],
      ),
    for (final mediaId in project.missingMediaIds)
      MediaHealth(
        mediaId: mediaId,
        availability: MediaAvailability.missingReference,
        clipLabels: labelsByMedia[mediaId] ?? const [],
        detail:
            'Clips reference media "$mediaId" but the project has '
            'no record of it. Relink by importing a replacement, '
            'or remove those clips.',
      ),
  ];
}

/// A candidate replacement file for relinking, as probed by the
/// platform layer.
class RelinkCandidate {
  const RelinkCandidate({
    required this.uri,
    required this.kind,
    this.duration,
    this.width,
    this.height,
    this.fileSizeBytes,
    this.fileModifiedAt,
    this.contentHash,
  });

  final String uri;
  final MediaKind kind;
  final Duration? duration;
  final int? width;
  final int? height;
  final int? fileSizeBytes;
  final DateTime? fileModifiedAt;
  final String? contentHash;

  String get fileName {
    final trimmed = uri.replaceAll('\\', '/');
    final slash = trimmed.lastIndexOf('/');
    return slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
  }
}

/// Outcome of validating a relink candidate.
class RelinkVerdict {
  const RelinkVerdict({this.refusals = const [], this.warnings = const []});

  /// Hard refusals: relink must not proceed.
  final List<String> refusals;

  /// Mismatches the user may accept explicitly.
  final List<String> warnings;

  bool get isRefused => refusals.isNotEmpty;
  bool get needsConfirmation => refusals.isEmpty && warnings.isNotEmpty;
  bool get isClean => refusals.isEmpty && warnings.isEmpty;

  String get summary => [...refusals, ...warnings].join(' ');
}

/// Validates [candidate] as a replacement for [asset].
///
/// [requiredSourceOut] is the furthest source instant any clip
/// reads (max clip sourceOut); a shorter replacement would cut
/// clips off and is refused. Pass null when unknown.
RelinkVerdict validateRelink(
  MediaAsset asset,
  RelinkCandidate candidate, {
  Duration? requiredSourceOut,
}) {
  final refusals = <String>[];
  final warnings = <String>[];
  if (candidate.kind != asset.kind) {
    refusals.add(
      'Replacement is ${candidate.kind.name} media but '
      '"${asset.displayName}" is ${asset.kind.name}; relink refused.',
    );
  }
  if (requiredSourceOut != null &&
      candidate.duration != null &&
      candidate.duration! < requiredSourceOut) {
    refusals.add(
      'Replacement is ${_secs(candidate.duration!)} long but clips '
      'read up to ${_secs(requiredSourceOut)} of '
      '"${asset.displayName}"; relink refused (it would cut clips).',
    );
  }
  if (asset.duration != null && candidate.duration != null) {
    final diff = (candidate.duration! - asset.duration!).abs();
    final tolerance = Duration(
      microseconds: (asset.duration!.inMicroseconds * 0.02).round() + 500000,
    );
    if (diff > tolerance) {
      warnings.add(
        'Duration differs: was ${_secs(asset.duration!)}, '
        'replacement is ${_secs(candidate.duration!)}.',
      );
    }
  }
  if (asset.width != null &&
      asset.height != null &&
      candidate.width != null &&
      candidate.height != null &&
      (asset.width != candidate.width || asset.height != candidate.height)) {
    warnings.add(
      'Dimensions differ: was ${asset.width}x${asset.height}, '
      'replacement is ${candidate.width}x${candidate.height}.',
    );
  }
  if (asset.contentHash != null &&
      candidate.contentHash != null &&
      _sameHashScheme(asset.contentHash!, candidate.contentHash!) &&
      asset.contentHash != candidate.contentHash) {
    warnings.add(
      'Content hash differs — this is not byte-identical to the '
      'original media.',
    );
  } else if (asset.fileSizeBytes != null &&
      candidate.fileSizeBytes != null &&
      asset.fileSizeBytes != candidate.fileSizeBytes &&
      asset.contentHash == null) {
    warnings.add(
      'File size differs: was ${asset.fileSizeBytes} bytes, '
      'replacement is ${candidate.fileSizeBytes} bytes.',
    );
  }
  return RelinkVerdict(refusals: refusals, warnings: warnings);
}

String _secs(Duration d) => '${(d.inMicroseconds / 1e6).toStringAsFixed(1)}s';

/// Furthest source instant clips read from [mediaId], or null
/// when no clip uses it / only freeze frames do.
Duration? requiredSourceOutFor(Project project, String mediaId) {
  Duration? furthest;
  for (final track in project.timeline.tracks) {
    for (final clip in track.clips) {
      if (clip.mediaId != mediaId) continue;
      final out = clip.freezeFrame
          ? clip.sourceIn + const Duration(milliseconds: 1)
          : clip.sourceOut;
      if (furthest == null || out > furthest) furthest = out;
    }
  }
  return furthest;
}

/// One folder-relink assignment (asset → candidate file).
class RelinkMatch {
  const RelinkMatch({
    required this.asset,
    required this.candidate,
    required this.matchedBy,
  });

  final MediaAsset asset;
  final RelinkCandidate candidate;

  /// `hash`, `name+size` or `name`.
  final String matchedBy;
}

/// Result of matching missing assets against a folder listing.
class FolderRelinkPlan {
  const FolderRelinkPlan({
    required this.matches,
    required this.unmatched,
    required this.ambiguous,
  });

  final List<RelinkMatch> matches;

  /// Assets with no candidate in the folder.
  final List<MediaAsset> unmatched;

  /// Assets with several equally-good candidates (never guessed).
  final List<MediaAsset> ambiguous;
}

String _baseName(String uri) {
  final trimmed = uri.replaceAll('\\', '/');
  final slash = trimmed.lastIndexOf('/');
  return (slash >= 0 ? trimmed.substring(slash + 1) : trimmed).toLowerCase();
}

/// Matches [missing] assets to [candidates] (files found in a
/// folder the user picked). Each candidate is used at most once.
/// Priority: exact content hash, then file name + size, then
/// unique file name. Ties at the best available level are
/// ambiguous and left for the user.
FolderRelinkPlan planFolderRelink(
  List<MediaAsset> missing,
  List<RelinkCandidate> candidates,
) {
  final remaining = [...candidates];
  final matches = <RelinkMatch>[];
  final unmatched = <MediaAsset>[];
  final ambiguous = <MediaAsset>[];

  List<RelinkCandidate> byHash(MediaAsset a) => a.contentHash == null
      ? const []
      : [
          for (final c in remaining)
            if (c.contentHash != null &&
                _sameHashScheme(a.contentHash!, c.contentHash!) &&
                c.contentHash == a.contentHash)
              c,
        ];
  List<RelinkCandidate> byNameSize(MediaAsset a) => a.fileSizeBytes == null
      ? const []
      : [
          for (final c in remaining)
            if (_baseName(c.uri) == _baseName(a.uri) &&
                c.fileSizeBytes == a.fileSizeBytes)
              c,
        ];
  List<RelinkCandidate> byName(MediaAsset a) => [
    for (final c in remaining)
      if (_baseName(c.uri) == _baseName(a.uri)) c,
  ];

  for (final asset in missing) {
    var level = 'hash';
    var found = byHash(asset);
    if (found.isEmpty) {
      level = 'name+size';
      found = byNameSize(asset);
    }
    if (found.isEmpty) {
      level = 'name';
      found = byName(asset);
    }
    if (found.isEmpty) {
      unmatched.add(asset);
    } else if (found.length > 1) {
      ambiguous.add(asset);
    } else {
      remaining.remove(found.single);
      matches.add(
        RelinkMatch(asset: asset, candidate: found.single, matchedBy: level),
      );
    }
  }
  return FolderRelinkPlan(
    matches: matches,
    unmatched: unmatched,
    ambiguous: ambiguous,
  );
}

/// The asset record after relinking [asset] to [candidate]:
/// same id/kind/display name, new location + identity. Mode
/// becomes [mode] (linked to the replacement, or copied when
/// the app copied it into project storage first — then
/// [candidate] describes the copy and [originalUri] the source).
MediaAsset relinkedAsset(
  MediaAsset asset,
  RelinkCandidate candidate, {
  MediaReferenceMode mode = MediaReferenceMode.linked,
  String? originalUri,
}) {
  return asset.copyWith(
    uri: candidate.uri,
    mode: mode,
    duration: candidate.duration ?? asset.duration,
    width: candidate.width ?? asset.width,
    height: candidate.height ?? asset.height,
    // A proxy was generated from the old file; it must not be
    // served for the replacement.
    proxyUri: null,
    originalUri: originalUri,
    fileSizeBytes: candidate.fileSizeBytes,
    fileModifiedAt: candidate.fileModifiedAt,
    contentHash: candidate.contentHash,
  );
}
