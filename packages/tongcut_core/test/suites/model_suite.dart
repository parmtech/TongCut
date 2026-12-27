import 'package:tongcut_core/tongcut_core.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerModelSuite(Harness h) {
  h.test('canvas presets have blueprint dimensions', () {
    final v = CanvasSettings.vertical9x16();
    h.expectEq(v.width, 1080);
    h.expectEq(v.height, 1920);
    h.expectTrue(v.isPortrait);
    h.expectClose(v.aspectRatio, 9 / 16);
    final hz = CanvasSettings.horizontal16x9();
    h.expectEq(hz.width, 1920);
    h.expectTrue(hz.isLandscape);
    h.expectTrue(CanvasSettings.square1x1().isSquare);
    final p = CanvasSettings.portrait4x5();
    h.expectEq(p.width, 1080);
    h.expectEq(p.height, 1350);
    h.expectClose(p.aspectRatio, 4 / 5);
    final o = CanvasSettings.original(3840, 2160);
    h.expectEq(o.ratio, CanvasRatio.original);
    h.expectEq(CanvasSettings.custom(720, 720).ratio, CanvasRatio.custom);
  });

  h.test('canvas rejects non-positive dimensions', () {
    h.expectThrows<ArgumentError>(() => CanvasSettings(width: 0, height: 10));
    h.expectThrows<ArgumentError>(() => CanvasSettings(width: 10, height: -5));
  });

  h.test('canvas depth defaults are plain; depth round-trips', () {
    final plain = CanvasSettings.vertical9x16();
    h.expectTrue(plain.isPlain);
    h.expectTrue(plain.transformIsIdentity);
    h.expectFalse(plain.hasFrame);
    final depth = plain.copyWith(
      cropLeft: 0.1,
      cropBottom: 0.2,
      rotationQuarterTurns: 1,
      rotationDegrees: -12.5,
      flipHorizontal: true,
      zoom: 1.5,
      panX: 0.1,
      backgroundKind: CanvasBackgroundKind.blur,
      backgroundBlurSigma: 40,
      backgroundDim: 0.3,
      frameStyle: CanvasFrameStyle.double,
      frameWidthFraction: 0.02,
      frameColorArgb: 0xFFE8E277,
    );
    h.expectFalse(depth.isPlain);
    h.expectTrue(depth.hasFrame);
    h.expectEq(CanvasSettings.fromJson(depth.toJson()), depth);
    final image = depth.copyWith(
      backgroundKind: CanvasBackgroundKind.image,
      backgroundImagePath: '/media/bg.png',
    );
    h.expectEq(CanvasSettings.fromJson(image.toJson()), image);
    h.expectEq(
      image
          .copyWith(
            backgroundKind: CanvasBackgroundKind.colour,
            clearBackgroundImagePath: true,
          )
          .backgroundImagePath,
      null,
    );
  });

  h.test('canvas depth: pre-slice JSON loads with defaults', () {
    final old = CanvasSettings.fromJson({
      'width': 1080,
      'height': 1920,
      'ratio': 'vertical9x16',
      'backgroundColorArgb': 0xFF000000,
    });
    h.expectTrue(old.isPlain);
    h.expectEq(old.zoom, 1.0);
    h.expectEq(old.backgroundKind, CanvasBackgroundKind.colour);
  });

  h.test('canvas depth rejects invalid combinations', () {
    h.expectThrows<ArgumentError>(
      () => CanvasSettings(
          width: 100, height: 100, cropLeft: 0.6, cropRight: 0.4),
    );
    h.expectThrows<ArgumentError>(
      () => CanvasSettings(width: 100, height: 100, rotationQuarterTurns: 4),
    );
    h.expectThrows<ArgumentError>(
      () => CanvasSettings(width: 100, height: 100, zoom: 0),
    );
    h.expectThrows<ArgumentError>(
      () => CanvasSettings(
        width: 100,
        height: 100,
        backgroundKind: CanvasBackgroundKind.image,
      ),
    );
    h.expectThrows<FormatException>(
      () => CanvasSettings.fromJson({
        'width': 100,
        'height': 100,
        'backgroundKind': 'sparkles',
      }),
    );
  });

  h.test('clip derived values: end, source range, containsTime', () {
    final clip = vclip('x', 2, 4, sourceInSec: 10, speed: 2);
    h.expectEq(clip.end, sec(6));
    h.expectEq(clip.sourceDuration, sec(8));
    h.expectEq(clip.sourceOut, sec(18));
    h.expectTrue(clip.containsTime(sec(2)));
    h.expectTrue(clip.containsTime(sec(5.999)));
    h.expectFalse(clip.containsTime(sec(6)), 'end is exclusive');
    h.expectFalse(clip.containsTime(sec(1.999)));
  });

  h.test('freeze frame consumes no source', () {
    final clip = Clip(
      id: 'f',
      mediaId: 'm',
      start: Duration.zero,
      duration: sec(3),
      sourceIn: sec(7),
      freezeFrame: true,
    );
    h.expectEq(clip.sourceDuration, Duration.zero);
    h.expectEq(clip.sourceOut, sec(7));
  });

  h.test('clip validation rejects bad ranges', () {
    Clip make({
      Duration start = Duration.zero,
      Duration duration = const Duration(seconds: 1),
      double speed = 1,
    }) =>
        Clip(id: 'x', start: start, duration: duration, speed: speed);
    h.expectThrows<ArgumentError>(() => make(start: sec(-1)));
    h.expectThrows<ArgumentError>(() => make(duration: Duration.zero));
    h.expectThrows<ArgumentError>(() => make(duration: sec(-2)));
    h.expectThrows<ArgumentError>(() => make(speed: 0.09), 'speed');
    h.expectThrows<ArgumentError>(() => make(speed: 100.1), 'speed');
    h.expectThrows<ArgumentError>(() => make(speed: double.nan));
    // Boundaries are legal.
    h.expectEq(make(speed: 0.1).speed, 0.1);
    h.expectEq(make(speed: 100).speed, 100.0);
    h.expectThrows<ArgumentError>(
        () => Clip(id: '', start: Duration.zero, duration: sec(1)));
  });

  h.test('clip base values default and validate', () {
    final clip = vclip('x', 0, 2);
    h.expectEq(clip.baseValues[KeyframeProperty.opacity], 1.0);
    h.expectEq(clip.baseValues[KeyframeProperty.scale], 1.0);
    h.expectEq(clip.baseValues[KeyframeProperty.positionX], 0.0);
    h.expectThrows<ArgumentError>(() => Clip(
          id: 'x',
          start: Duration.zero,
          duration: sec(1),
          baseValues: const {KeyframeProperty.opacity: 1.5},
        ));
    h.expectThrows<ArgumentError>(
        () => clip.withBaseValue(KeyframeProperty.scale, 0));
    final faded = clip.withBaseValue(KeyframeProperty.opacity, 0.5);
    h.expectEq(faded.valueAt(KeyframeProperty.opacity, sec(1)), 0.5);
    h.expectEq(clip.valueAt(KeyframeProperty.opacity, sec(1)), 1.0,
        'original unchanged (immutable)');
  });

  h.test('clip copyWith can clear nullable fields', () {
    final clip = Clip(
      id: 't',
      mediaId: 'm',
      text: 'hello',
      start: Duration.zero,
      duration: sec(1),
    );
    h.expectEq(clip.copyWith().mediaId, 'm');
    h.expectEq(clip.copyWith(mediaId: null).mediaId, null);
    h.expectEq(clip.copyWith(text: null).text, null);
    h.expectEq(clip.copyWith(text: 'bye').text, 'bye');
  });

  h.test('track sorts clips, rejects overlap and duplicate ids', () {
    final track = Track(id: 'v', type: TrackType.video, clips: [
      vclip('b', 4, 4),
      vclip('a', 0, 4),
    ]);
    h.expectListEq([for (final c in track.clips) c.id], ['a', 'b']);
    h.expectEq(track.duration, sec(8));
    h.expectEq(track.clipAt(sec(4))?.id, 'b');
    h.expectEq(track.clipAt(sec(8)), null);
    h.expectThrows<ArgumentError>(
      () => Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 0, 4),
        vclip('b', 3, 4),
      ]),
      'overlap',
    );
    h.expectThrows<ArgumentError>(
      () => Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 0, 4),
        vclip('a', 4, 4),
      ]),
      'Duplicate clip id',
    );
    // Touching clips and gaps are fine.
    final gapped = Track(id: 'v', type: TrackType.video, clips: [
      vclip('a', 0, 2),
      vclip('b', 5, 2),
    ]);
    h.expectEq(gapped.clipAt(sec(3)), null, 'gap has no clip');
    h.expectEq(Track(id: 'e', type: TrackType.audio).duration, Duration.zero);
  });

  h.test('all seven track types exist', () {
    h.expectListEq(
      [for (final t in TrackType.values) t.name],
      ['video', 'overlay', 'text', 'sticker', 'audio', 'caption', 'effect'],
    );
  });

  h.test('timeline constructor enforces global id uniqueness', () {
    h.expectThrows<ArgumentError>(
      () => Timeline(tracks: [
        Track(id: 'v', type: TrackType.video),
        Track(id: 'v', type: TrackType.audio),
      ]),
      'Duplicate track id',
    );
    h.expectThrows<ArgumentError>(
      () => Timeline(tracks: [
        Track(id: 'v', type: TrackType.video, clips: [vclip('a', 0, 1)]),
        Track(id: 'o', type: TrackType.overlay, clips: [vclip('a', 0, 1)]),
      ]),
      'Duplicate clip id',
    );
    h.expectThrows<ArgumentError>(
      () => Timeline(
        tracks: [
          Track(id: 'v', type: TrackType.video, clips: [vclip('a', 0, 1)]),
        ],
        transitions: [
          Transition(id: 't', fromClipId: 'a', toClipId: 'ghost'),
        ],
      ),
      'missing clip',
    );
  });

  h.test('project.create gives one empty video track', () {
    final project = Project.create(
      id: 'p1',
      name: 'Draft',
      now: DateTime.utc(2026, 12, 25),
    );
    h.expectEq(project.timeline.tracks.length, 1);
    h.expectEq(project.timeline.tracks.single.type, TrackType.video);
    h.expectEq(project.duration, Duration.zero);
    h.expectEq(project.canvas.ratio, CanvasRatio.vertical9x16);
  });

  h.test('project media add/remove and missing-media detection', () {
    var project = richProject();
    h.expectTrue(project.missingMediaIds.isEmpty);
    project = project.removeMedia('media-1');
    h.expectListEq(project.missingMediaIds.toList(), ['media-1']);
    h.expectEq(
        project.timeline.clipCount, 4, 'removing media never deletes clips');
    h.expectThrows<ArgumentError>(() => project.removeMedia('media-1'));
    h.expectThrows<ArgumentError>(
      () => project.addMedia(
        MediaAsset(id: 'media-2', uri: '/x.mp4', kind: MediaKind.video),
      ),
      'already exists',
    );
    final touched = project.touched(DateTime.utc(2027));
    h.expectEq(touched.modifiedAt, DateTime.utc(2027));
    h.expectThrows<ArgumentError>(() => Project(
          id: 'p',
          name: 'x',
          canvas: CanvasSettings.square1x1(),
          timeline: Timeline.empty(),
          createdAt: DateTime.utc(2026),
          modifiedAt: DateTime.utc(2026),
          fps: 0,
        ));
  });

  h.test('id generator mints and skips existing ids', () {
    final ids = IdGenerator(['clip-3', 'track-video-1', 'custom']);
    h.expectEq(ids.next('clip'), 'clip-4');
    h.expectEq(ids.next('clip'), 'clip-5');
    h.expectEq(ids.next('track'), 'track-1');
    ids.observe('clip-10');
    h.expectEq(ids.next('clip'), 'clip-11');
  });

  h.test('equality is deep and hash-consistent', () {
    final a = richProject();
    final b = richProject();
    h.expectEq(a, b);
    h.expectEq(a.hashCode, b.hashCode);
    h.expectNotEq(a, a.copyWith(name: 'Other'));
    h.expectNotEq(
      vclip('x', 0, 2),
      vclip('x', 0, 2).copyWith(properties: const {'k': 1}),
    );
  });

  h.test('model collections are unmodifiable', () {
    final clip = vclip('x', 0, 2);
    h.expectThrows<UnsupportedError>(() => clip.properties['k'] = 1);
    h.expectThrows<UnsupportedError>(
        () => clip.baseValues[KeyframeProperty.opacity] = 0);
    final timeline = threeClipTimeline();
    h.expectThrows<UnsupportedError>(
        () => timeline.tracks.add(timeline.tracks.first));
    h.expectThrows<UnsupportedError>(() => timeline.tracks.first.clips.clear());
  });
}
