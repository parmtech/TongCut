import 'package:tongcut_core/tongcut_core.dart';

/// Honest demo timeline for S6: hand-made clips with no media behind them.
///
/// There is no imported media yet (that is S5) and no playback (S7), so
/// every label says "Demo" and the widget shows a "demo data" chip. The
/// clips are real [tongcut_core] model objects, so split / trim / move /
/// reorder exercise the exact code the real editor will use.
Timeline demoTimeline() {
  Clip clip(
    String id,
    String label,
    int startSec,
    int durationSec, {
    String? text,
  }) {
    return Clip(
      id: id,
      label: label,
      start: Duration(seconds: startSec),
      duration: Duration(seconds: durationSec),
      // Head-room in the (imaginary) source so trim-start can extend.
      sourceIn: const Duration(seconds: 2),
      text: text,
    );
  }

  return Timeline(
    tracks: [
      Track(
        id: 'track-video',
        type: TrackType.video,
        name: 'Video',
        clips: [
          clip('v1', 'Demo clip A', 0, 6),
          clip('v2', 'Demo clip B', 6, 5),
          clip('v3', 'Demo clip C', 11, 4),
        ],
      ),
      Track(
        id: 'track-overlay',
        type: TrackType.overlay,
        name: 'Overlay',
        clips: [clip('o1', 'Demo overlay', 2, 5)],
      ),
      Track(
        id: 'track-text',
        type: TrackType.text,
        name: 'Text',
        clips: [
          clip('t1', 'Demo title', 1, 4, text: 'Demo title'),
          clip('t2', 'Demo subtitle', 8, 4, text: 'Demo subtitle'),
        ],
      ),
      Track(
        id: 'track-audio',
        type: TrackType.audio,
        name: 'Audio',
        clips: [clip('a1', 'Demo music (no audio file)', 0, 15)],
      ),
    ],
  );
}
