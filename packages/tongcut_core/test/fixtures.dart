/// Shared fixtures for the core suites.
library;

import 'package:tongcut_core/tongcut_core.dart';

import 'harness.dart';

/// A video clip [id] at [startSec] lasting [durationSec].
Clip vclip(
  String id,
  double startSec,
  double durationSec, {
  String? mediaId = 'media-1',
  double sourceInSec = 0,
  double speed = 1.0,
}) {
  return Clip(
    id: id,
    mediaId: mediaId,
    label: id,
    start: sec(startSec),
    duration: sec(durationSec),
    sourceIn: sec(sourceInSec),
    speed: speed,
  );
}

/// Timeline with one video track `v1` holding clips a(0-4s) b(4-8s)
/// c(8-12s), plus an empty audio track `a1`.
Timeline threeClipTimeline() {
  return Timeline(tracks: [
    Track(id: 'v1', type: TrackType.video, clips: [
      vclip('a', 0, 4),
      vclip('b', 4, 4, sourceInSec: 10),
      vclip('c', 8, 4, sourceInSec: 20),
    ]),
    Track(id: 'a1', type: TrackType.audio),
  ]);
}

/// A rich project exercising every model feature, for round-trips.
Project richProject() {
  final timeline = Timeline(
    tracks: [
      Track(id: 'v1', type: TrackType.video, name: 'Main', clips: [
        Clip(
          id: 'clip-1',
          mediaId: 'media-1',
          label: 'Intro',
          start: Duration.zero,
          duration: sec(4),
          sourceIn: sec(2),
          speed: 0.5,
          baseValues: const {KeyframeProperty.opacity: 0.9},
          keyframeTracks: [
            KeyframeTrack(KeyframeProperty.scale, [
              Keyframe(time: Duration.zero, value: 1.0),
              Keyframe(
                time: sec(2),
                value: 1.5,
                easingToNext: Easing.easeInOut,
              ),
              Keyframe(time: sec(4), value: 1.2),
            ]),
            KeyframeTrack(KeyframeProperty.positionX, [
              Keyframe(time: sec(1), value: -0.25),
              Keyframe(time: sec(3), value: 0.25, easingToNext: Easing.hold),
            ]),
          ],
          properties: const {
            'filter': 'warm',
            'filterStrength': 0.75,
            'nested': {
              'x': 1,
              'flags': [true, false]
            },
          },
        ),
        vclip('clip-2', 4, 4, mediaId: 'media-2', sourceInSec: 5),
      ]),
      Track(id: 't1', type: TrackType.text, clips: [
        Clip(
          id: 'text-1',
          start: sec(1),
          duration: sec(3),
          text: 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ',
          properties: const {'fontSize': 48, 'colorArgb': 0xFFE8E277},
        ),
      ]),
      Track(
        id: 'au1',
        type: TrackType.audio,
        muted: true,
        clips: [
          Clip(
            id: 'music-1',
            mediaId: 'media-3',
            start: Duration.zero,
            duration: sec(8),
            keyframeTracks: [
              KeyframeTrack(KeyframeProperty.volume, [
                Keyframe(time: Duration.zero, value: 0.0),
                Keyframe(time: sec(1), value: 0.8),
                Keyframe(time: sec(8), value: 0.0),
              ]),
            ],
          ),
        ],
      ),
      Track(id: 'cap1', type: TrackType.caption, hidden: true),
      Track(id: 'fx1', type: TrackType.effect, locked: true),
      Track(id: 'ov1', type: TrackType.overlay),
      Track(id: 'st1', type: TrackType.sticker),
    ],
    transitions: [
      Transition(
        id: 'tr-1',
        fromClipId: 'clip-1',
        toClipId: 'clip-2',
        kind: TransitionKind.dissolve,
        duration: ms(600),
        params: const {'softness': 0.5},
      ),
    ],
    markers: [
      TimelineMarker(id: 'm-1', time: sec(4), label: 'Beat drop'),
      TimelineMarker(id: 'm-2', time: Duration.zero, label: 'Start'),
    ],
  );
  return Project(
    id: 'project-1',
    name: 'My First Edit',
    canvas: CanvasSettings.vertical9x16(),
    timeline: timeline,
    mediaAssets: [
      MediaAsset(
        id: 'media-1',
        uri: '/videos/intro.mp4',
        kind: MediaKind.video,
        mode: MediaReferenceMode.copied,
        duration: sec(30),
        width: 3840,
        height: 2160,
        proxyUri: '/proxies/intro-720p.mp4',
        displayName: 'intro.mp4',
      ),
      MediaAsset(id: 'media-2', uri: '/videos/b.mp4', kind: MediaKind.video),
      MediaAsset(id: 'media-3', uri: '/music/song.mp3', kind: MediaKind.audio),
    ],
    createdAt: DateTime.utc(2026, 12, 25, 10),
    modifiedAt: DateTime.utc(2026, 12, 25, 11, 30),
    fps: 30,
  );
}
