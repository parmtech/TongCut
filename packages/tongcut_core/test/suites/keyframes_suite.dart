import 'package:tongcut_core/tongcut_core.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerKeyframesSuite(Harness h) {
  KeyframeTrack opacityTrack() => KeyframeTrack(KeyframeProperty.opacity, [
        Keyframe(time: sec(1), value: 0.0),
        Keyframe(time: sec(3), value: 1.0),
      ]);

  h.test('easing curves hit endpoints and known midpoints', () {
    for (final easing in Easing.values) {
      h.expectClose(applyEasing(easing, 0), 0);
      h.expectClose(applyEasing(easing, 1), 1);
    }
    h.expectClose(applyEasing(Easing.linear, 0.3), 0.3);
    h.expectClose(applyEasing(Easing.easeIn, 0.5), 0.25);
    h.expectClose(applyEasing(Easing.easeOut, 0.5), 0.75);
    h.expectClose(applyEasing(Easing.easeInOut, 0.5), 0.5);
    h.expectClose(applyEasing(Easing.easeInOut, 0.25), 0.125);
    h.expectClose(applyEasing(Easing.hold, 0.99), 0);
    h.expectClose(applyEasing(Easing.linear, -1), 0, 1e-9, 'clamped');
    h.expectClose(applyEasing(Easing.linear, 2), 1, 1e-9, 'clamped');
  });

  h.test('linear interpolation, holds outside the keyframed range', () {
    final track = opacityTrack();
    h.expectClose(track.valueAt(Duration.zero, fallback: 0.5), 0.0);
    h.expectClose(track.valueAt(sec(1), fallback: 0.5), 0.0);
    h.expectClose(track.valueAt(sec(2), fallback: 0.5), 0.5);
    h.expectClose(track.valueAt(sec(2.5), fallback: 0.5), 0.75);
    h.expectClose(track.valueAt(sec(3), fallback: 0.5), 1.0);
    h.expectClose(track.valueAt(sec(99), fallback: 0.5), 1.0);
  });

  h.test('empty track falls back to base value', () {
    final track = KeyframeTrack(KeyframeProperty.volume);
    h.expectTrue(track.isEmpty);
    h.expectClose(track.valueAt(sec(5), fallback: 0.8), 0.8);
  });

  h.test('eased interpolation uses left keyframe easing', () {
    final track = KeyframeTrack(KeyframeProperty.scale, [
      Keyframe(time: Duration.zero, value: 1, easingToNext: Easing.easeIn),
      Keyframe(time: sec(2), value: 2, easingToNext: Easing.easeOut),
      Keyframe(time: sec(4), value: 3),
    ]);
    h.expectClose(track.valueAt(sec(1), fallback: 1), 1.25);
    h.expectClose(track.valueAt(sec(3), fallback: 1), 2.75);
    final hold = KeyframeTrack(KeyframeProperty.opacity, [
      Keyframe(time: Duration.zero, value: 0.2, easingToNext: Easing.hold),
      Keyframe(time: sec(2), value: 0.9),
    ]);
    h.expectClose(hold.valueAt(sec(1.999), fallback: 1), 0.2);
    h.expectClose(hold.valueAt(sec(2), fallback: 1), 0.9);
  });

  h.test('upsert inserts sorted and replaces same-time keyframe', () {
    var track = KeyframeTrack(KeyframeProperty.rotation);
    track = track.upsert(Keyframe(time: sec(2), value: 90));
    track = track.upsert(Keyframe(time: Duration.zero, value: 0));
    track = track.upsert(Keyframe(time: sec(2), value: 45));
    h.expectEq(track.keyframes.length, 2);
    h.expectListEq(
      [for (final kf in track.keyframes) kf.value],
      [0.0, 45.0],
    );
    h.expectClose(track.valueAt(sec(1), fallback: 0), 22.5);
    final removed = track.removeAt(sec(2));
    h.expectEq(removed.keyframes.length, 1);
    h.expectEq(track.removeAt(sec(9)).keyframes.length, 2,
        'removing absent keyframe is a no-op');
  });

  h.test('keyframe validation: ranges, duplicates, negative time', () {
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.opacity,
          [Keyframe(time: Duration.zero, value: 1.2)],
        ));
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.volume,
          [Keyframe(time: Duration.zero, value: 4.1)],
        ));
    h.expectEq(
      KeyframeTrack(KeyframeProperty.volume, [
        Keyframe(time: Duration.zero, value: 4),
      ]).keyframes.single.value,
      4.0,
      'volume boost to 4x is legal',
    );
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.scale,
          [Keyframe(time: Duration.zero, value: 0)],
        ));
    h.expectThrows<ArgumentError>(
      () => KeyframeTrack(KeyframeProperty.opacity, [
        Keyframe(time: sec(1), value: 0),
        Keyframe(time: sec(1), value: 1),
      ]),
      'Duplicate',
    );
    h.expectThrows<ArgumentError>(() => Keyframe(time: sec(-1), value: 0));
    // Position/rotation accept any finite value.
    final track = KeyframeTrack(KeyframeProperty.rotation, [
      Keyframe(time: Duration.zero, value: -720),
      Keyframe(time: sec(1), value: 720),
    ]);
    h.expectClose(track.valueAt(ms(500), fallback: 0), 0);
  });

  h.test('clip valueAt combines base value and keyframes', () {
    final clip = Clip(
      id: 'x',
      start: sec(10),
      duration: sec(4),
      baseValues: const {KeyframeProperty.opacity: 0.4},
      keyframeTracks: [opacityTrack()],
    );
    h.expectClose(clip.valueAt(KeyframeProperty.opacity, sec(2)), 0.5);
    h.expectClose(
      clip.valueAt(KeyframeProperty.volume, sec(2)),
      1.0,
    );
    h.expectClose(
        clip.valueAtTimelineTime(KeyframeProperty.opacity, sec(12)), 0.5);
    h.expectClose(
      clip.valueAtTimelineTime(KeyframeProperty.opacity, sec(0)),
      0.0,
    );
    h.expectClose(
        clip.valueAtTimelineTime(KeyframeProperty.opacity, sec(99)), 1.0);
  });

  h.test('keyframe beyond clip duration rejected', () {
    final clip = vclip('x', 0, 2);
    h.expectThrows<ArgumentError>(() => clip.upsertKeyframe(
          KeyframeProperty.opacity,
          Keyframe(time: sec(3), value: 0),
        ));
    h.expectThrows<ArgumentError>(() => Clip(
          id: 'x',
          start: Duration.zero,
          duration: sec(2),
          keyframeTracks: [
            KeyframeTrack(KeyframeProperty.opacity, [
              Keyframe(time: sec(3), value: 0),
            ]),
          ],
        ));
    // Exactly at the end is legal.
    final ok = clip.upsertKeyframe(
      KeyframeProperty.opacity,
      Keyframe(time: sec(2), value: 0),
    );
    h.expectEq(
        ok.keyframeTracks[KeyframeProperty.opacity]!.keyframes.length, 1);
    final cleared = ok.removeKeyframe(KeyframeProperty.opacity, sec(2));
    h.expectTrue(cleared.keyframeTracks.isEmpty, 'empty tracks are dropped');
  });

  h.test('split keeps keyframe animation continuous', () {
    final clip = Clip(
      id: 'x',
      mediaId: 'm',
      start: Duration.zero,
      duration: sec(4),
      keyframeTracks: [
        KeyframeTrack(KeyframeProperty.opacity, [
          Keyframe(time: Duration.zero, value: 0),
          Keyframe(time: sec(4), value: 1),
        ]),
      ],
    );
    final (left, right) = clip.splitAt(sec(1), newClipId: 'x2');
    h.expectClose(left.valueAt(KeyframeProperty.opacity, sec(1)), 0.25);
    h.expectClose(
      right.valueAt(KeyframeProperty.opacity, Duration.zero),
      0.25,
    );
    h.expectClose(right.valueAt(KeyframeProperty.opacity, sec(3)), 1.0);
    h.expectClose(right.valueAt(KeyframeProperty.opacity, sec(1.5)), 0.625);
    // Original untouched.
    h.expectClose(clip.valueAt(KeyframeProperty.opacity, sec(1)), 0.25);
  });

  h.test('split exactly on a keyframe shares it with both halves', () {
    final clip = Clip(
      id: 'x',
      start: Duration.zero,
      duration: sec(4),
      keyframeTracks: [
        KeyframeTrack(KeyframeProperty.scale, [
          Keyframe(time: Duration.zero, value: 1),
          Keyframe(time: sec(2), value: 2),
          Keyframe(time: sec(4), value: 1),
        ]),
      ],
    );
    final (left, right) = clip.splitAt(sec(2), newClipId: 'x2');
    h.expectClose(left.valueAt(KeyframeProperty.scale, sec(2)), 2);
    h.expectClose(right.valueAt(KeyframeProperty.scale, Duration.zero), 2);
    h.expectClose(right.valueAt(KeyframeProperty.scale, sec(2)), 1);
  });

  h.test('trim re-windows keyframes', () {
    final clip = Clip(
      id: 'x',
      mediaId: 'm',
      start: sec(2),
      duration: sec(4),
      sourceIn: sec(10),
      keyframeTracks: [
        KeyframeTrack(KeyframeProperty.opacity, [
          Keyframe(time: Duration.zero, value: 0),
          Keyframe(time: sec(4), value: 1),
        ]),
      ],
    );
    final headTrimmed = clip.trimStart(sec(2));
    h.expectClose(
        headTrimmed.valueAt(KeyframeProperty.opacity, Duration.zero), 0.5);
    h.expectClose(headTrimmed.valueAt(KeyframeProperty.opacity, sec(2)), 1.0);
    final tailTrimmed = clip.trimEnd(sec(-2));
    h.expectClose(tailTrimmed.valueAt(KeyframeProperty.opacity, sec(2)), 0.5);
    // Extending the head shifts keyframes right, value holds before.
    final extended = clip.trimStart(sec(-2));
    h.expectClose(
        extended.valueAt(KeyframeProperty.opacity, Duration.zero), 0.0);
    h.expectClose(extended.valueAt(KeyframeProperty.opacity, sec(2)), 0.0);
    h.expectClose(extended.valueAt(KeyframeProperty.opacity, sec(6)), 1.0);
  });

  h.test('window outside keyframed range synthesizes held values', () {
    final track = KeyframeTrack(KeyframeProperty.opacity, [
      Keyframe(time: sec(2), value: 0.3),
      Keyframe(time: sec(3), value: 0.6),
    ]);
    final before = track.window(Duration.zero, sec(1));
    h.expectClose(before.valueAt(Duration.zero, fallback: 1), 0.3);
    h.expectClose(before.valueAt(sec(1), fallback: 1), 0.3);
    final after = track.window(sec(5), sec(1));
    h.expectClose(after.valueAt(Duration.zero, fallback: 1), 0.6);
    h.expectClose(after.valueAt(sec(1), fallback: 1), 0.6);
    // Negative from = head extension: keyframes shift right, held value.
    final extended = track.window(sec(-1), sec(5));
    h.expectClose(extended.valueAt(Duration.zero, fallback: 1), 0.3);
    h.expectClose(extended.valueAt(sec(3), fallback: 1), 0.3);
    h.expectClose(extended.valueAt(sec(4), fallback: 1), 0.6);
    h.expectThrows<ArgumentError>(() => track.window(sec(1), sec(-1)));
  });

  h.test('timeline keyframe edits respect locked tracks', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, locked: true, clips: [
        vclip('a', 0, 4),
      ]),
    ]);
    h.expectThrows<StateError>(() => timeline.upsertKeyframe(
          'a',
          KeyframeProperty.opacity,
          Keyframe(time: sec(1), value: 0),
        ));
    final open = threeClipTimeline().upsertKeyframe(
      'a',
      KeyframeProperty.volume,
      Keyframe(time: sec(1), value: 0.5),
    );
    h.expectClose(
      open.clipById('a')!.valueAt(KeyframeProperty.volume, sec(1)),
      0.5,
    );
    final base = open.setClipBaseValue('a', KeyframeProperty.opacity, 0.7);
    h.expectClose(
      base.clipById('a')!.valueAt(KeyframeProperty.opacity, sec(1)),
      0.7,
    );
  });

  h.test('effect-parameter properties validate, evaluate, round-trip', () {
    // Ranges mirror the editor sliders / FFmpeg parameters.
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.blur,
          [Keyframe(time: sec(0), value: 51)],
        ));
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.denoise,
          [Keyframe(time: sec(0), value: 31)],
        ));
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.brightness,
          [Keyframe(time: sec(0), value: -101)],
        ));
    h.expectThrows<ArgumentError>(() => KeyframeTrack(
          KeyframeProperty.effectOpacity,
          [Keyframe(time: sec(0), value: 1.5)],
        ));
    final track = KeyframeTrack(KeyframeProperty.blur, [
      Keyframe(time: sec(0), value: 0),
      Keyframe(time: sec(2), value: 20),
    ]);
    h.expectClose(track.valueAt(sec(1), fallback: 0), 10);
    h.expectEq(effectKeyframeProperties.length, 6);
    h.expectEq(keyframePropertyDefaults[KeyframeProperty.effectOpacity], 1.0);
    // JSON round-trip through the track shape.
    final restored = KeyframeTrack.fromJson(track.toJson());
    h.expectEq(restored, track);
    // Split/trim windows carry effect tracks like transform ones.
    final windowed = track.window(sec(1), sec(1));
    h.expectClose(windowed.valueAt(Duration.zero, fallback: 0), 10);
    h.expectClose(windowed.valueAt(sec(1), fallback: 0), 20);
  });
}
