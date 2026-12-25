import 'package:tongcut_core/tongcut_core.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerTimelineSuite(Harness h) {
  h.test('split in the middle: timing and source advance', () {
    final timeline =
        threeClipTimeline().splitClip('b', sec(6), newClipId: 'b2');
    final track = timeline.trackById('v1')!;
    h.expectListEq([for (final c in track.clips) c.id], ['a', 'b', 'b2', 'c']);
    final left = timeline.clipById('b')!;
    final right = timeline.clipById('b2')!;
    h.expectEq(left.start, sec(4));
    h.expectEq(left.duration, sec(2));
    h.expectEq(right.start, sec(6));
    h.expectEq(right.duration, sec(2));
    h.expectEq(left.sourceIn, sec(10));
    h.expectEq(right.sourceIn, sec(12), 'source advances by offset*speed');
    h.expectEq(timeline.duration, sec(12), 'total duration preserved');
  });

  h.test('split respects speed for source advance', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 0, 4, sourceInSec: 10, speed: 2),
      ]),
    ]).splitClip('a', sec(1), newClipId: 'a2');
    h.expectEq(timeline.clipById('a2')!.sourceIn, sec(12));
  });

  h.test('split at boundaries and outside throws', () {
    final timeline = threeClipTimeline();
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('b', sec(4), newClipId: 'x'), 'strictly');
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('b', sec(8), newClipId: 'x'), 'strictly');
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('b', sec(3), newClipId: 'x'));
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('b', sec(9), newClipId: 'x'));
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('ghost', sec(5), newClipId: 'x'), 'not found');
    h.expectThrows<ArgumentError>(
        () => timeline.splitClip('b', sec(6), newClipId: 'a'),
        'already exists');
  });

  h.test('split freeze frame keeps source instant', () {
    final clip = Clip(
      id: 'f',
      mediaId: 'm',
      start: Duration.zero,
      duration: sec(4),
      sourceIn: sec(7),
      freezeFrame: true,
    );
    final (left, right) = clip.splitAt(sec(1), newClipId: 'f2');
    h.expectEq(left.sourceIn, sec(7));
    h.expectEq(right.sourceIn, sec(7));
    h.expectTrue(right.freezeFrame);
  });

  h.test('trim start/end adjust timing and source', () {
    var timeline = threeClipTimeline();
    timeline = timeline.trimClipStart('b', sec(1));
    var b = timeline.clipById('b')!;
    h.expectEq(b.start, sec(5));
    h.expectEq(b.duration, sec(3));
    h.expectEq(b.sourceIn, sec(11));
    timeline = timeline.trimClipEnd('b', sec(-1));
    b = timeline.clipById('b')!;
    h.expectEq(b.duration, sec(2));
    h.expectEq(b.end, sec(7));
  });

  h.test('trim extend into neighbour or past limits throws', () {
    final timeline = threeClipTimeline();
    h.expectThrows<ArgumentError>(
        () => timeline.trimClipEnd('a', sec(1)), 'overlap');
    h.expectThrows<ArgumentError>(
        () => timeline.trimClipStart('b', sec(-1)), 'overlap');
    h.expectThrows<ArgumentError>(
        () => timeline.trimClipStart('a', sec(-1)), 'before 0');
    h.expectThrows<ArgumentError>(
        () => timeline.trimClipStart('a', sec(4)), 'non-positive');
    h.expectThrows<ArgumentError>(
        () => timeline.trimClipEnd('a', sec(-4)), 'non-positive');
    // Extending head before source start: b sourceIn=10 at speed 1,
    // but neighbour blocks first; use a lone clip.
    final lone = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 5, 4, sourceInSec: 1),
      ]),
    ]);
    h.expectThrows<ArgumentError>(
        () => lone.trimClipStart('a', sec(-2)), 'source');
    final extended = lone.trimClipStart('a', sec(-1));
    h.expectEq(extended.clipById('a')!.start, sec(4));
    h.expectEq(extended.clipById('a')!.sourceIn, Duration.zero);
  });

  h.test('delete leaves gap; ripple delete closes it', () {
    final deleted = threeClipTimeline().removeClip('b');
    h.expectEq(deleted.clipById('c')!.start, sec(8), 'gap preserved');
    h.expectEq(deleted.duration, sec(12));

    final rippled = threeClipTimeline().removeClip('b', ripple: true);
    h.expectEq(rippled.clipById('c')!.start, sec(4));
    h.expectEq(rippled.duration, sec(8));
    h.expectEq(rippled.clipById('a')!.start, Duration.zero);

    // Ripple with a pre-existing gap before the deleted clip:
    // gap before is preserved, later clips shift by clip duration.
    final gapped = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 0, 2),
        vclip('b', 4, 2),
        vclip('c', 8, 2),
      ]),
    ]).removeClip('b', ripple: true);
    h.expectEq(gapped.clipById('c')!.start, sec(6));
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().removeClip('ghost'), 'not found');
  });

  h.test('move clip within track, overlap and negative rejected', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 0, 2),
        vclip('b', 6, 2),
      ]),
    ]);
    final moved = timeline.moveClip('b', sec(2));
    h.expectEq(moved.clipById('b')!.start, sec(2));
    h.expectThrows<ArgumentError>(
        () => timeline.moveClip('b', sec(1)), 'overlaps');
    h.expectThrows<ArgumentError>(() => timeline.moveClip('b', sec(-1)));
  });

  h.test('move clip across tracks requires same type', () {
    var timeline = threeClipTimeline().addTrack(
      Track(id: 'v2', type: TrackType.video),
    );
    timeline = timeline.moveClip('c', sec(0), toTrackId: 'v2');
    h.expectEq(timeline.locateClip('c')!.$1.id, 'v2');
    h.expectEq(timeline.trackById('v1')!.clips.length, 2);
    h.expectThrows<ArgumentError>(
      () => threeClipTimeline().moveClip('a', sec(0), toTrackId: 'a1'),
      'Cannot move',
    );
  });

  h.test('reorder re-packs clips back-to-back', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('a', 2, 2),
        vclip('b', 6, 3),
        vclip('c', 12, 1),
      ]),
    ]).reorderClip('v', 'c', 0);
    final clips = timeline.trackById('v')!.clips;
    h.expectListEq([for (final c in clips) c.id], ['c', 'a', 'b']);
    h.expectEq(clips[0].start, sec(2), 'packs from original first start');
    h.expectEq(clips[1].start, sec(3));
    h.expectEq(clips[2].start, sec(5));
    h.expectEq(timeline.duration, sec(8));
    h.expectThrows<RangeError>(
        () => threeClipTimeline().reorderClip('v1', 'a', 3));
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().reorderClip('v1', 'ghost', 0));
  });

  h.test('duplicate after original; blocked duplicate throws', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [vclip('a', 0, 2)]),
    ]).duplicateClip('a', 'a2');
    h.expectEq(timeline.clipById('a2')!.start, sec(2));
    h.expectEq(timeline.clipById('a2')!.mediaId, 'media-1');
    // b is adjacent after a in the fixture, so default placement blocks.
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().duplicateClip('a', 'a2'), 'overlaps');
    final placed =
        threeClipTimeline().duplicateClip('a', 'a2', atStart: sec(12));
    h.expectEq(placed.clipById('a2')!.start, sec(12));
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().duplicateClip('a', 'b'), 'already exists');
  });

  h.test('speed change preserves source range by default', () {
    final timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [vclip('a', 0, 4)]),
    ]);
    final faster = timeline.setClipSpeed('a', 2);
    h.expectEq(faster.clipById('a')!.duration, sec(2));
    h.expectEq(faster.clipById('a')!.sourceDuration, sec(4));
    final slower = timeline.setClipSpeed('a', 0.5);
    h.expectEq(slower.clipById('a')!.duration, sec(8));
    final kept = timeline.setClipSpeed('a', 2, keepTimelineDuration: true);
    h.expectEq(kept.clipById('a')!.duration, sec(4));
    h.expectEq(kept.clipById('a')!.sourceDuration, sec(8));
    h.expectThrows<ArgumentError>(() => timeline.setClipSpeed('a', 0.05));
    h.expectThrows<ArgumentError>(() => timeline.setClipSpeed('a', 101));
    // Slowing down into a neighbour is rejected, not clamped.
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().setClipSpeed('a', 0.5), 'overlap');
  });

  h.test('add clip / track validation', () {
    final timeline = threeClipTimeline();
    h.expectThrows<ArgumentError>(
        () => timeline.addClip('v1', vclip('x', 2, 2)), 'overlaps');
    h.expectThrows<ArgumentError>(
        () => timeline.addClip('v1', vclip('a', 20, 2)), 'already exists');
    h.expectThrows<ArgumentError>(
        () => timeline.addClip('ghost', vclip('x', 0, 1)), 'not found');
    final added = timeline.addClip(
        'a1',
        Clip(
          id: 'music',
          mediaId: 'media-9',
          start: Duration.zero,
          duration: sec(12),
        ));
    h.expectEq(added.clipCount, 4);
    h.expectThrows<ArgumentError>(
        () => timeline.addTrack(Track(id: 'v1', type: TrackType.text)));
    final inserted = timeline.addTrack(
      Track(id: 't1', type: TrackType.text),
      index: 0,
    );
    h.expectEq(inserted.tracks.first.id, 't1');
    h.expectThrows<RangeError>(() =>
        timeline.addTrack(Track(id: 't2', type: TrackType.text), index: 9));
  });

  h.test('remove/move/update track', () {
    var timeline = threeClipTimeline();
    timeline = timeline.moveTrack('a1', 0);
    h.expectEq(timeline.tracks.first.id, 'a1');
    h.expectThrows<RangeError>(() => timeline.moveTrack('a1', 2));
    final removed = timeline.removeTrack('v1');
    h.expectEq(removed.clipCount, 0);
    h.expectThrows<ArgumentError>(() => timeline.removeTrack('ghost'));

    final muted = threeClipTimeline().updateTrack(
      threeClipTimeline().trackById('a1')!.copyWith(muted: true, solo: true),
    );
    h.expectTrue(muted.trackById('a1')!.muted);
    h.expectThrows<ArgumentError>(
      () => threeClipTimeline().updateTrack(
        Track(id: 'v1', type: TrackType.video),
      ),
      'only change name/flags',
    );
  });

  h.test('locked track rejects clip edits but can be unlocked', () {
    var timeline = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, locked: true, clips: [
        vclip('a', 0, 4),
        vclip('b', 4, 4),
      ]),
    ]);
    h.expectThrows<StateError>(
        () => timeline.splitClip('a', sec(2), newClipId: 'x'), 'locked');
    h.expectThrows<StateError>(() => timeline.removeClip('a'), 'locked');
    h.expectThrows<StateError>(
        () => timeline.addClip('v', vclip('x', 8, 1)), 'locked');
    h.expectThrows<StateError>(() => timeline.removeTrack('v'), 'locked');
    h.expectThrows<StateError>(
        () => timeline.trimClipEnd('a', sec(-1)), 'locked');
    timeline = timeline.updateTrack(
      timeline.trackById('v')!.copyWith(locked: false),
    );
    h.expectEq(timeline.splitClip('a', sec(2), newClipId: 'x').clipCount, 3);
  });

  h.test('transitions: add, validate adjacency/duration/uniqueness', () {
    var timeline = threeClipTimeline();
    timeline = timeline.addTransition(Transition(
      id: 'tr1',
      fromClipId: 'a',
      toClipId: 'b',
      duration: ms(500),
    ));
    h.expectEq(timeline.transitionAfter('a')?.id, 'tr1');
    h.expectEq(timeline.transitionAfter('b'), null);
    h.expectThrows<ArgumentError>(
      () => timeline.addTransition(Transition(
        id: 'tr2',
        fromClipId: 'a',
        toClipId: 'b',
      )),
      'already exists',
    );
    h.expectThrows<ArgumentError>(
      () => threeClipTimeline().addTransition(Transition(
        id: 'tr',
        fromClipId: 'a',
        toClipId: 'c',
      )),
      'adjacent',
    );
    h.expectThrows<ArgumentError>(
      () => threeClipTimeline().addTransition(Transition(
        id: 'tr',
        fromClipId: 'a',
        toClipId: 'b',
        duration: sec(5),
      )),
      'shorter',
    );
    h.expectThrows<ArgumentError>(
      () => Transition(
        id: 'tr',
        fromClipId: 'a',
        toClipId: 'b',
        kind: TransitionKind.cut,
        duration: ms(100),
      ),
      'zero duration',
    );
    final cut = threeClipTimeline().addTransition(Transition(
      id: 'tr',
      fromClipId: 'a',
      toClipId: 'b',
      kind: TransitionKind.cut,
      duration: Duration.zero,
    ));
    h.expectEq(cut.transitions.length, 1);
    final withoutCut = cut.removeTransition('tr');
    h.expectEq(withoutCut.transitions.length, 0);
    h.expectEq(cut.transitions.length, 1, 'original unchanged');
    h.expectThrows<ArgumentError>(() => withoutCut.removeTransition('tr'));
  });

  h.test('transitions prune when clips move/delete, remap on split', () {
    Timeline withTransition() => threeClipTimeline().addTransition(
          Transition(id: 'tr', fromClipId: 'a', toClipId: 'b'),
        );
    h.expectEq(withTransition().removeClip('b').transitions.length, 0);
    h.expectEq(
      withTransition().moveClip('b', sec(20)).transitions.length,
      0,
      'no longer adjacent',
    );
    h.expectEq(
      withTransition().trimClipEnd('a', sec(-1)).transitions.length,
      0,
      'gap opened at the cut',
    );
    // Split the source clip: transition now leaves from the right half.
    final splitFrom = withTransition().splitClip('a', sec(2), newClipId: 'a2');
    h.expectEq(splitFrom.transitions.single.fromClipId, 'a2');
    h.expectEq(splitFrom.transitions.single.toClipId, 'b');
    // Split the target clip: transition still targets the left half.
    final splitTo = withTransition().splitClip('b', sec(6), newClipId: 'b2');
    h.expectEq(splitTo.transitions.single.fromClipId, 'a');
    h.expectEq(splitTo.transitions.single.toClipId, 'b');
    // Ripple delete of an earlier clip keeps adjacency of a->b.
    final rippled = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        vclip('x', 0, 2),
        vclip('a', 2, 4),
        vclip('b', 6, 4),
      ]),
    ])
        .addTransition(Transition(id: 'tr', fromClipId: 'a', toClipId: 'b'))
        .removeClip('x', ripple: true);
    h.expectEq(rippled.transitions.length, 1);
    h.expectEq(rippled.clipById('a')!.start, Duration.zero);
  });

  h.test('markers add/remove/sort and snapping', () {
    var timeline = threeClipTimeline()
        .addMarker(TimelineMarker(id: 'm2', time: sec(6), label: 'B'))
        .addMarker(TimelineMarker(id: 'm1', time: sec(2), label: 'A'));
    h.expectListEq([for (final m in timeline.markers) m.id], ['m1', 'm2']);
    h.expectThrows<ArgumentError>(
        () => timeline.addMarker(TimelineMarker(id: 'm1', time: sec(1))));
    timeline = timeline.removeMarker('m1');
    h.expectEq(timeline.markers.length, 1);
    h.expectThrows<ArgumentError>(() => timeline.removeMarker('m1'));

    final t = threeClipTimeline();
    h.expectEq(t.snapTime(ms(4050)), sec(4), 'snaps to clip edge');
    h.expectEq(t.snapTime(ms(3900)), sec(4));
    h.expectEq(t.snapTime(sec(6)), sec(6), 'nothing close: unchanged');
    h.expectEq(t.snapTime(Duration.zero), Duration.zero);
    h.expectEq(
      t.snapTime(ms(4300), threshold: ms(500)),
      sec(4),
      'wider threshold snaps further',
    );
  });

  h.test('replace clip media keeps timing', () {
    final timeline = threeClipTimeline()
        .replaceClipMedia('b', 'media-new', sourceIn: sec(3));
    final b = timeline.clipById('b')!;
    h.expectEq(b.mediaId, 'media-new');
    h.expectEq(b.sourceIn, sec(3));
    h.expectEq(b.start, sec(4));
    h.expectEq(b.duration, sec(4));
    final cleared = timeline.replaceClipMedia('b', null);
    h.expectEq(cleared.clipById('b')!.mediaId, null);
  });

  h.test('edits never mutate the original timeline', () {
    final original = threeClipTimeline();
    original.splitClip('b', sec(6), newClipId: 'b2');
    original.removeClip('a', ripple: true);
    h.expectEq(original.clipCount, 3);
    h.expectEq(original.clipById('b')!.duration, sec(4));
  });
}
