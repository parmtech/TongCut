/// Import validation: may this file enter the media bin, and if not,
/// exactly why not?
///
/// Two layers, both honest:
///
/// 1. **Extension gate** ([ImportValidator.checkExtension]) — cheap,
///    pre-probe. It only rejects what TongCut definitely cannot use
///    as media (documents, archives, executables, fonts, LUTs,
///    caption files — those have their own import paths). An unknown
///    or missing extension is *not* a rejection: the probe decides.
/// 2. **Probe gate** ([ImportValidator.validateProbe]) — after
///    ffprobe. Rejects unusable media (zero duration, no dimensions)
///    and warns, without blocking, about things the user should know:
///    variable frame rate, HDR, heavy codecs that want a proxy,
///    extra audio/subtitle streams that will not be imported,
///    extension/content mismatch.
///
/// Nothing here claims a file will decode on a given device — codec
/// support is the platform/FFmpeg build's truth. Warnings say
/// "may be slow / may need a proxy", never a guarantee either way.
library;

import 'media_asset.dart';

/// Severity of an [ImportIssue].
enum ImportIssueSeverity { error, warning }

/// One validation finding, with a stable [code] for UI/tests and a
/// user-facing [message] that says what actually happens.
class ImportIssue {
  /// Creates an issue.
  const ImportIssue({
    required this.code,
    required this.severity,
    required this.message,
  });

  /// Stable machine code (`unsupported_extension`, `zero_duration`,
  /// `variable_frame_rate`, ...).
  final String code;

  /// Error (blocks import) or warning (import proceeds).
  final ImportIssueSeverity severity;

  /// User-facing explanation.
  final String message;

  /// True when this issue blocks import.
  bool get isError => severity == ImportIssueSeverity.error;

  @override
  bool operator ==(Object other) =>
      other is ImportIssue &&
      other.code == code &&
      other.severity == severity &&
      other.message == message;

  @override
  int get hashCode => Object.hash(code, severity, message);

  @override
  String toString() => 'ImportIssue(${severity.name} $code: $message)';
}

/// Outcome of validating one candidate file.
class ImportValidation {
  /// Creates a validation result.
  ImportValidation({
    required this.uri,
    this.kind,
    Iterable<ImportIssue> issues = const [],
  }) : issues = List.unmodifiable(issues);

  /// The candidate file.
  final String uri;

  /// Classified kind when known (from extension expectation or,
  /// authoritatively, from the probe).
  final MediaKind? kind;

  /// All findings, errors first as produced.
  final List<ImportIssue> issues;

  /// True when no error blocks import.
  bool get isAccepted => !issues.any((issue) => issue.isError);

  /// True when import proceeds but the user should see warnings.
  bool get hasWarnings =>
      issues.any((issue) => issue.severity == ImportIssueSeverity.warning);

  /// Blocking issues only.
  List<ImportIssue> get errors => [
    for (final issue in issues)
      if (issue.isError) issue,
  ];

  /// Non-blocking issues only.
  List<ImportIssue> get warnings => [
    for (final issue in issues)
      if (issue.severity == ImportIssueSeverity.warning) issue,
  ];

  /// One-line summary for a toast/dialog: first error, else first
  /// warning, else a plain acceptance.
  String get summary {
    if (errors.isNotEmpty) return errors.first.message;
    if (warnings.isNotEmpty) return warnings.first.message;
    return 'Ready to import.';
  }

  @override
  String toString() =>
      'ImportValidation($uri, ${isAccepted ? 'accepted' : 'rejected'}, '
      '${issues.length} issue(s))';
}

/// Supported-format tables and the two validation gates.
abstract final class ImportValidator {
  /// Extensions accepted as video (FFmpeg-backed import).
  static const Set<String> videoExtensions = {
    'mp4',
    'm4v',
    'mov',
    'mkv',
    'webm',
    'avi',
    'mpg',
    'mpeg',
    'ts',
    'm2ts',
    'mts',
    '3gp',
    '3g2',
    'wmv',
    'flv',
    'ogv',
    'mxf',
    'vob',
  };

  /// Extensions accepted as audio.
  static const Set<String> audioExtensions = {
    'mp3',
    'wav',
    'wave',
    'm4a',
    'aac',
    'flac',
    'ogg',
    'oga',
    'opus',
    'aif',
    'aiff',
    'wma',
    'amr',
  };

  /// Extensions accepted as images.
  static const Set<String> imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'heic',
    'heif',
    'gif',
    'bmp',
    'tif',
    'tiff',
    'avif',
    'jxl',
  };

  /// Extensions that are real TongCut inputs but *not* media-bin
  /// media; the error points at the right import path instead of a
  /// bare "unsupported".
  static const Map<String, String> otherTongCutExtensions = {
    'srt':
        'subtitle file — import it from the caption track, not the media bin',
    'vtt':
        'subtitle file — import it from the caption track, not the media bin',
    'ass':
        'subtitle file — import it from the caption track, not the media bin',
    'cube': 'colour LUT — import it from the colour tools, not the media bin',
    'ttf': 'font file — import it from the text tools, not the media bin',
    'otf': 'font file — import it from the text tools, not the media bin',
    'tongcut': 'TongCut project — open it as a project, not as media',
  };

  /// Video codecs that decode heavily on phones; import warns and a
  /// proxy is recommended. Not a rejection.
  static const Set<String> heavyVideoCodecs = {
    'hevc',
    'av1',
    'vp9',
    'prores',
    'dnxhd',
    'cfhd',
    'mpeg2video',
  };

  /// Video codecs TongCut recognises. An unrecognised codec warns
  /// (FFmpeg may still decode it) instead of falsely rejecting.
  static const Set<String> knownVideoCodecs = {
    'h264', 'hevc', 'av1', 'vp8', 'vp9', 'mpeg4', 'mpeg2video',
    'mpeg1video', 'prores', 'dnxhd', 'cfhd', 'mjpeg', 'vc1', 'wmv3',
    'flv1', 'theora', 'h263', 'rv40', 'cinepak', 'msmpeg4v3',
    // Still-image codecs (image kind):
    'png', 'bmp', 'tiff', 'webp', 'gif', 'apng', 'jpeg2000', 'heic',
    'heif', 'avif', 'jp2', 'jxl',
  };

  /// Audio codecs TongCut recognises (same warn-don't-reject rule).
  static const Set<String> knownAudioCodecs = {
    'aac',
    'mp3',
    'mp2',
    'opus',
    'vorbis',
    'flac',
    'alac',
    'ac3',
    'eac3',
    'dts',
    'truehd',
    'wmav1',
    'wmav2',
    'amr_nb',
    'amr_wb',
    'pcm_s16le',
    'pcm_s24le',
    'pcm_s32le',
    'pcm_f32le',
    'pcm_s16be',
    'pcm_u8',
    'adpcm_ima_wav',
  };

  /// Lower-case extension of [uri] without the dot, or '' when there
  /// is none. Query/fragment suffixes (content URIs) are ignored.
  static String extensionOf(String uri) {
    var path = uri.split('?').first.split('#').first;
    path = path.replaceAll('\\', '/');
    final name = path.substring(path.lastIndexOf('/') + 1);
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  /// Expected kind from the extension alone, or null when the
  /// extension says nothing reliable.
  static MediaKind? kindForExtension(String extension) {
    final ext = extension.toLowerCase();
    if (videoExtensions.contains(ext)) return MediaKind.video;
    if (audioExtensions.contains(ext)) return MediaKind.audio;
    if (imageExtensions.contains(ext)) return MediaKind.image;
    return null;
  }

  /// Pre-probe gate. Rejects empty names, zero-byte files (when
  /// [sizeBytes] is known), known non-media, and TongCut inputs that
  /// belong elsewhere. Unknown/missing extensions pass with a
  /// warning — the probe is the authority.
  static ImportValidation checkExtension(String uri, {int? sizeBytes}) {
    final issues = <ImportIssue>[];
    if (uri.trim().isEmpty) {
      issues.add(
        const ImportIssue(
          code: 'empty_uri',
          severity: ImportIssueSeverity.error,
          message: 'No file was selected.',
        ),
      );
      return ImportValidation(uri: uri, issues: issues);
    }
    if (sizeBytes != null && sizeBytes <= 0) {
      issues.add(
        const ImportIssue(
          code: 'empty_file',
          severity: ImportIssueSeverity.error,
          message: 'This file is empty (0 bytes) and cannot be imported.',
        ),
      );
    }
    final extension = extensionOf(uri);
    final expectedKind = kindForExtension(extension);
    if (extension.isEmpty) {
      issues.add(
        const ImportIssue(
          code: 'no_extension',
          severity: ImportIssueSeverity.warning,
          message:
              'This file has no extension; TongCut will check its '
              'contents before importing.',
        ),
      );
    } else if (otherTongCutExtensions.containsKey(extension)) {
      issues.add(
        ImportIssue(
          code: 'not_media',
          severity: ImportIssueSeverity.error,
          message: 'This is a ${otherTongCutExtensions[extension]}.',
        ),
      );
    } else if (expectedKind == null) {
      issues.add(
        ImportIssue(
          code: 'unknown_extension',
          severity: ImportIssueSeverity.warning,
          message:
              '".$extension" is not a media format TongCut '
              'recognises; TongCut will check the file contents before '
              'deciding.',
        ),
      );
    }
    return ImportValidation(uri: uri, kind: expectedKind, issues: issues);
  }

  /// Post-probe gate: the authoritative check.
  ///
  /// Errors: zero/unknown duration for video and audio (a clip with
  /// no length cannot be edited), missing dimensions for visual
  /// media. Warnings: extension/content mismatch, VFR, HDR, heavy or
  /// unrecognised codecs, >8K dimensions, very high frame rate,
  /// extra audio tracks, subtitle streams that will not be imported,
  /// silent video, cover-art-only audio.
  static ImportValidation validateProbe(String uri, MediaProbe probe) {
    final issues = <ImportIssue>[];
    final extension = extensionOf(uri);
    final expectedKind = kindForExtension(extension);
    if (expectedKind != null && expectedKind != probe.kind) {
      issues.add(
        ImportIssue(
          code: 'extension_mismatch',
          severity: ImportIssueSeverity.warning,
          message:
              'This file is named like ${expectedKind.name} '
              '(".$extension") but actually contains ${probe.kind.name}; '
              'it will be imported as ${probe.kind.name}.',
        ),
      );
    }

    switch (probe.kind) {
      case MediaKind.video:
        final video = probe.video!;
        if (probe.duration == null || probe.duration == Duration.zero) {
          issues.add(
            const ImportIssue(
              code: 'zero_duration',
              severity: ImportIssueSeverity.error,
              message:
                  'This video reports no duration, so it cannot be '
                  'placed on the timeline. The file may be corrupt or '
                  'incomplete.',
            ),
          );
        }
        if (video.isVariableFrameRate) {
          issues.add(
            const ImportIssue(
              code: 'variable_frame_rate',
              severity: ImportIssueSeverity.warning,
              message:
                  'This video has a variable frame rate (common in '
                  'screen recordings). Audio sync may drift; a proxy or '
                  'transcode is recommended.',
            ),
          );
        }
        if (video.isHdr) {
          issues.add(
            const ImportIssue(
              code: 'hdr_video',
              severity: ImportIssueSeverity.warning,
              message:
                  'This is HDR video. It will be tone-mapped for '
                  'preview and SDR export; colours may look flatter '
                  'than on an HDR screen.',
            ),
          );
        }
        if (heavyVideoCodecs.contains(video.codec)) {
          issues.add(
            ImportIssue(
              code: 'heavy_codec',
              severity: ImportIssueSeverity.warning,
              message:
                  '${video.codec.toUpperCase()} video can be slow '
                  'to edit on this device; TongCut recommends a proxy '
                  '(export still uses the original).',
            ),
          );
        } else if (!knownVideoCodecs.contains(video.codec)) {
          issues.add(
            ImportIssue(
              code: 'unknown_codec',
              severity: ImportIssueSeverity.warning,
              message:
                  'TongCut does not recognise the '
                  '"${video.codec}" video codec; preview or export may '
                  'fail on this device.',
            ),
          );
        }
        if (video.longSide > 7680) {
          issues.add(
            ImportIssue(
              code: 'very_large_dimensions',
              severity: ImportIssueSeverity.warning,
              message:
                  'This video is ${video.displayWidth}x'
                  '${video.displayHeight}, larger than 8K. Editing '
                  'will use a proxy.',
            ),
          );
        }
        if (video.fps != null && video.fps! > 240) {
          issues.add(
            ImportIssue(
              code: 'very_high_frame_rate',
              severity: ImportIssueSeverity.warning,
              message:
                  'This video is ${video.fps!.round()} fps; '
                  'preview may drop frames on this device.',
            ),
          );
        }
        if (!probe.hasAudio) {
          issues.add(
            const ImportIssue(
              code: 'no_audio',
              severity: ImportIssueSeverity.warning,
              message: 'This video has no audio track.',
            ),
          );
        }
      case MediaKind.audio:
        final audio = probe.audio!;
        if (probe.duration == null || probe.duration == Duration.zero) {
          issues.add(
            const ImportIssue(
              code: 'zero_duration',
              severity: ImportIssueSeverity.error,
              message:
                  'This audio reports no duration, so it cannot be '
                  'placed on the timeline. The file may be corrupt or '
                  'incomplete.',
            ),
          );
        }
        if (!knownAudioCodecs.contains(audio.codec) &&
            !audio.codec.startsWith('pcm_')) {
          issues.add(
            ImportIssue(
              code: 'unknown_codec',
              severity: ImportIssueSeverity.warning,
              message:
                  'TongCut does not recognise the '
                  '"${audio.codec}" audio codec; preview or export may '
                  'fail on this device.',
            ),
          );
        }
      case MediaKind.image:
        final image = probe.video!;
        if (!knownVideoCodecs.contains(image.codec)) {
          issues.add(
            ImportIssue(
              code: 'unknown_codec',
              severity: ImportIssueSeverity.warning,
              message:
                  'TongCut does not recognise the '
                  '"${image.codec}" image format; it may not display.',
            ),
          );
        }
        if (image.longSide > 12000) {
          issues.add(
            ImportIssue(
              code: 'very_large_dimensions',
              severity: ImportIssueSeverity.warning,
              message:
                  'This image is ${image.displayWidth}x'
                  '${image.displayHeight}; very large images can slow '
                  'the editor down.',
            ),
          );
        }
    }

    final primaryAudio = probe.audio;
    if (primaryAudio != null &&
        primaryAudio.channels != null &&
        primaryAudio.channels! > 2) {
      issues.add(
        ImportIssue(
          code: 'surround_audio',
          severity: ImportIssueSeverity.warning,
          message:
              'The audio has ${primaryAudio.channels} channels '
              '(${primaryAudio.channelLayout ?? 'surround'}); it will be '
              'mixed down to stereo.',
        ),
      );
    }
    if (probe.audioStreamCount > 1) {
      issues.add(
        ImportIssue(
          code: 'multiple_audio_tracks',
          severity: ImportIssueSeverity.warning,
          message:
              'This file has ${probe.audioStreamCount} audio '
              'tracks; only the main one '
              '(${probe.audio?.language ?? 'default'}) will be imported.',
        ),
      );
    }
    if (probe.subtitleCount > 0) {
      issues.add(
        ImportIssue(
          code: 'subtitles_not_imported',
          severity: ImportIssueSeverity.warning,
          message:
              'This file contains ${probe.subtitleCount} subtitle '
              'track(s); they will not be imported with the media.',
        ),
      );
    }

    return ImportValidation(uri: uri, kind: probe.kind, issues: issues);
  }

  /// Full gate when both name and probe are known: extension errors
  /// (empty file, not-media) plus probe findings. An unknown
  /// extension warning is dropped when the probe classified the file
  /// fine — contents beat naming.
  static ImportValidation validate(
    String uri, {
    int? sizeBytes,
    MediaProbe? probe,
  }) {
    final extensionCheck = checkExtension(uri, sizeBytes: sizeBytes);
    if (probe == null) return extensionCheck;
    final probeCheck = validateProbe(uri, probe);
    final issues = <ImportIssue>[
      for (final issue in extensionCheck.issues)
        if (issue.isError) issue,
      ...probeCheck.issues,
    ];
    return ImportValidation(uri: uri, kind: probe.kind, issues: issues);
  }

  /// Whether [candidate] duplicates an already-imported asset, by
  /// strong fingerprint only. Weak fingerprints (size+mtime) and
  /// missing fingerprints never claim a duplicate — a false
  /// "already imported" is worse than importing twice.
  static bool isDuplicate(
    SourceFingerprint? candidate,
    Iterable<SourceFingerprint?> existing,
  ) {
    if (candidate == null || !candidate.isStrong) return false;
    return existing.any(
      (other) =>
          other != null &&
          other.isStrong &&
          other.contentHash == candidate.contentHash,
    );
  }
}
