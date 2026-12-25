/// Reverse and freeze-frame filter builders.
///
/// Reverse caveat that shapes this API: FFmpeg's `reverse`/`areverse`
/// buffer the *entire* clip in memory before emitting the first
/// frame. For long/high-resolution clips that is gigabytes, so the
/// model includes a memory estimate and a chunking plan (reverse in
/// segments, then concatenate the reversed segments in reverse
/// order) instead of pretending one filter call always works.
///
/// Freeze is offered three ways, because they fit different graph
/// shapes: a single-input trim/loop/concat graph (freeze mid-clip
/// for a hold duration), the two-input `freezeframes` filter
/// (replace a frame range with one frame), and `tpad` clone padding
/// (freeze-hold at clip start/end).
library;

import 'ffmpeg_expr.dart';

/// Reverse settings + memory/chunk planning.
class ReverseSettings {
  const ReverseSettings({
    this.reverseAudio = true,
    this.maxChunkDuration = const Duration(seconds: 30),
  });

  final bool reverseAudio;

  /// Longest segment reversed in one filter invocation when
  /// chunking. 30 s of 4K is already ~7 GB of raw frames — see
  /// [estimateReverseMemoryBytes]; chunk by memory, not just time,
  /// for large frames.
  final Duration maxChunkDuration;

  /// Video filter string.
  String get videoFilter => 'reverse';

  /// Audio filter string (null when [reverseAudio] is off).
  String? get audioFilter => reverseAudio ? 'areverse' : null;

  /// Filter-complex graph reversing the video (and audio) input to
  /// `[vout]`/`[aout]`. [videoInput]/[audioInput] are FFmpeg input
  /// indices — both 0 for a single file with both streams; pass a
  /// different [audioInput] when audio comes from a second input.
  String filterComplexGraph({
    required bool hasAudio,
    int videoInput = 0,
    int audioInput = 0,
  }) {
    final parts = <String>['[$videoInput:v]reverse[vout]'];
    if (hasAudio && reverseAudio) {
      parts.add('[$audioInput:a]areverse[aout]');
    }
    return parts.join(';');
  }

  /// Raw-frame bytes FFmpeg must buffer to reverse [duration] of
  /// [frameWidth]×[frameHeight] at [fps], assuming yuv420p
  /// (1.5 bytes/pixel). Audio buffering is negligible beside video
  /// and omitted. This is an estimate for gating/chunking, not an
  /// exact allocator prediction.
  static int estimateReverseMemoryBytes({
    required Duration duration,
    required double fps,
    required int frameWidth,
    required int frameHeight,
  }) {
    if (fps <= 0 || frameWidth <= 0 || frameHeight <= 0) {
      throw ArgumentError('fps and frame dimensions must be positive');
    }
    final frames = duration.inMicroseconds / 1e6 * fps;
    return (frames * frameWidth * frameHeight * 1.5).round();
  }

  /// Splits [duration] into chunk ranges (start, end) each at most
  /// [maxChunkDuration] and, when [maxMemoryBytes] is given, small
  /// enough for the memory budget. Chunks are returned in *output*
  /// order: reverse each chunk, then concatenate in the order
  /// returned (last source chunk first). A single-element result
  /// means no chunking is needed.
  List<({Duration start, Duration end})> chunkPlan({
    required Duration duration,
    double? fps,
    int? frameWidth,
    int? frameHeight,
    int? maxMemoryBytes,
  }) {
    if (duration <= Duration.zero) {
      throw ArgumentError('duration must be > 0');
    }
    var chunkMicros = maxChunkDuration.inMicroseconds;
    if (maxMemoryBytes != null) {
      if (fps == null || frameWidth == null || frameHeight == null) {
        throw ArgumentError(
          'fps/frameWidth/frameHeight are required with maxMemoryBytes',
        );
      }
      final bytesPerSecond = fps * frameWidth * frameHeight * 1.5;
      final memoryMicros = (maxMemoryBytes / bytesPerSecond * 1e6).floor();
      if (memoryMicros <= 0) {
        throw ArgumentError('maxMemoryBytes cannot hold even one frame');
      }
      if (memoryMicros < chunkMicros) chunkMicros = memoryMicros;
    }
    final totalMicros = duration.inMicroseconds;
    final chunks = <({Duration start, Duration end})>[];
    var end = totalMicros;
    while (end > 0) {
      final start = end - chunkMicros < 0 ? 0 : end - chunkMicros;
      chunks.add((
        start: Duration(microseconds: start),
        end: Duration(microseconds: end),
      ));
      end = start;
    }
    return chunks;
  }

  static const List<String> warnings = [
    'Reverse buffers the whole segment in memory before output '
        'starts; long or 4K clips must be chunked (see chunkPlan).',
    'Reversed audio is unintelligible by design; consider muting or '
        'replacing it instead of reversing dialogue/music.',
  ];
}

/// Freeze-frame settings: hold the frame at [at] for [holdDuration],
/// pushing later content later (total duration grows by the hold).
class FreezeSettings {
  const FreezeSettings({
    required this.at,
    required this.holdDuration,
    required this.fps,
  });

  /// Time of the frame to freeze (clip-local).
  final Duration at;

  /// How long the frozen frame is held, in addition to its normal
  /// single-frame display.
  final Duration holdDuration;

  final double fps;

  /// Index of the frozen frame.
  int get frameIndex => (at.inMicroseconds / 1e6 * fps).floor();

  /// Number of extra held frames.
  int get holdFrames => (holdDuration.inMicroseconds / 1e6 * fps).round();

  void validate({Duration? clipDuration}) {
    if (fps <= 0) throw ArgumentError.value(fps, 'fps', 'must be > 0');
    if (at < Duration.zero) throw ArgumentError('at must be >= 0');
    if (holdDuration <= Duration.zero) {
      throw ArgumentError('holdDuration must be > 0');
    }
    if (clipDuration != null && at >= clipDuration) {
      throw ArgumentError('freeze point is at/after the clip end');
    }
  }

  /// Single-input filter-complex graph: split → trim pre / loop the
  /// frozen frame / trim post → concat. Input `[0:v]`, output
  /// `[vout]`. Audio is untouched by this graph; the caller must
  /// delay audio after the freeze point by [holdDuration] (e.g.
  /// split audio the same way with `adelay`/silence) or accept
  /// A/V drift — stated here so it is not discovered in QA.
  String filterComplexGraph({Duration? clipDuration}) {
    validate(clipDuration: clipDuration);
    final atSec = at.inMicroseconds / 1e6;
    final frameSec = 1 / fps;
    final loops = holdFrames;
    // loop filter: loop=<extra repeats>:size=1:start=0 repeats the
    // single trimmed frame; setpts rebuilds CFR timestamps.
    return '[0:v]split=3[pre][frz][post];'
        '[pre]trim=0:${fmtNum(atSec)},setpts=PTS-STARTPTS[preout];'
        '[frz]trim=${fmtNum(atSec)}:${fmtNum(atSec + frameSec)},'
        'setpts=PTS-STARTPTS,loop=loop=$loops:size=1:start=0,'
        'setpts=N/(${fmtNum(fps)}*TB)[frzout];'
        '[post]trim=${fmtNum(atSec + frameSec)},'
        'setpts=PTS-STARTPTS[postout];'
        '[preout][frzout][postout]concat=n=3:v=1:a=0[vout]';
  }

  /// Two-input `freezeframes` variant: replaces frames
  /// [firstFrame]..[lastFrame] of the first input with frame
  /// [replaceFrame] of the second input. Duration does NOT grow —
  /// this overwrites a range rather than inserting a hold. Use when
  /// the graph already has a second (e.g. still-image) input.
  static String freezeFramesFilter({
    required int firstFrame,
    required int lastFrame,
    required int replaceFrame,
  }) {
    if (firstFrame < 0 || lastFrame < firstFrame || replaceFrame < 0) {
      throw ArgumentError(
        'need 0 <= firstFrame <= lastFrame and replaceFrame >= 0',
      );
    }
    return 'freezeframes=first=$firstFrame:last=$lastFrame:'
        'replace=$replaceFrame';
  }

  /// `tpad` clone-padding filter for a freeze-hold at the clip end
  /// ([atEnd] true) or start (false). Simplest graph shape; only
  /// works at the edges.
  String tpadFilter({required bool atEnd}) {
    validate();
    return atEnd
        ? 'tpad=stop_mode=clone:stop_duration=${fmtNum(holdDuration.inMicroseconds / 1e6)}'
        : 'tpad=start_mode=clone:start_duration=${fmtNum(holdDuration.inMicroseconds / 1e6)}';
  }
}
