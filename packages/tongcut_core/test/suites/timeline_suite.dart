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
  h.test('ripple delete closes gap, plain delete keeps it', () {
    final rippled = threeClipTimeline().removeClip('b', ripple: true);
    h.expectEq(rippled.clipById('c')!.start, sec(4));
    h.expectEq(rippled.duration, sec(8));
    final plain = threeClipTimeline().removeClip('b');
    h.expectEq(plain.clipById('c')!.start, sec(8));
  });

  h.test('ripple trim end shifts following clips both ways', () {
    final shorter = threeClipTimeline().trimClipEnd('a', sec(-1), ripple: true);
    h.expectEq(shorter.clipById('a')!.duration, sec(3));
    h.expectEq(shorter.clipById('b')!.start, sec(3));
    h.expectEq(shorter.clipById('c')!.start, sec(7));
    final longer = threeClipTimeline().trimClipEnd('a', sec(1), ripple: true);
    h.expectEq(longer.clipById('b')!.start, sec(5));
    h.expectEq(longer.duration, sec(13));
    // Non-ripple extend into a neighbour still refuses.
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().trimClipEnd('a', sec(1)));
  });

  h.test('ripple trim start anchors start, shifts following', () {
    final t = threeClipTimeline().trimClipStart('b', sec(1), ripple: true);
    final b = t.clipById('b')!;
    h.expectEq(b.start, sec(4), 'start anchored');
    h.expectEq(b.duration, sec(3));
    h.expectEq(b.sourceIn, sec(11), 'source head trimmed');
    h.expectEq(t.clipById('c')!.start, sec(7), 'following pulled left');
    final extended =
        threeClipTimeline().trimClipStart('b', sec(-2), ripple: true);
    h.expectEq(extended.clipById('b')!.duration, sec(6));
    h.expectEq(extended.clipById('b')!.sourceIn, sec(8));
    h.expectEq(extended.clipById('c')!.start, sec(10));
  });

  h.test('ripple duplicate inserts copy and shifts following', () {
    final t = threeClipTimeline().duplicateClip('b', 'b-copy', ripple: true);
    h.expectListEq([for (final c in t.trackById('v1')!.clips) c.id],
        ['a', 'b', 'b-copy', 'c']);
    final copy = t.clipById('b-copy')!;
    h.expectEq(copy.start, sec(8));
    h.expectEq(copy.sourceIn, sec(10), 'same source window');
    h.expectEq(t.clipById('c')!.start, sec(12));
    h.expectEq(t.duration, sec(16));
    h.expectThrows<ArgumentError>(() => threeClipTimeline()
        .duplicateClip('b', 'x', atStart: sec(20), ripple: true));
    // Plain duplicate into the packed neighbour still refuses.
    h.expectThrows<ArgumentError>(
        () => threeClipTimeline().duplicateClip('b', 'x'));
  });

  h.test('replace media keeps timing, effects, keyframes', () {
    final rich = Timeline(tracks: [
      Track(id: 'v', type: TrackType.video, clips: [
        Clip(
          id: 'a',
          mediaId: 'old',
          label: 'Old',
          start: sec(2),
          duration: sec(4),
          sourceIn: sec(3),
          speed: 2,
          properties: const {'filter': 'warm'},
          baseValues: const {KeyframeProperty.opacity: 0.5},
        ),
      ]),
    ]);
    final t = rich.replaceClipMedia('a', 'new', label: 'New');
    final a = t.clipById('a')!;
    h.expectEq(a.mediaId, 'new');
    h.expectEq(a.label, 'New');
    h.expectEq(a.start, sec(2));
    h.expectEq(a.duration, sec(4));
    h.expectEq(a.sourceIn, sec(3), 'sourceIn kept by default');
    h.expectEq(a.speed, 2.0);
    h.expectEq(a.properties['filter'], 'warm');
    h.expectEq(a.baseValues[KeyframeProperty.opacity], 0.5);
  });

  h.test('reverse and freeze are exclusive, media-only states', () {
    final t = threeClipTimeline().setClipReversed('b', true);
    h.expectEq(t.clipById('b')!.reversed, true);
    final frozen = t.setClipFreezeFrame('b', freeze: true, atSource: sec(12));
    h.expectEq(frozen.clipById('b')!.freezeFrame, true);
    h.expectEq(frozen.clipById('b')!.reversed, false, 'freeze clears reverse');
    h.expectEq(frozen.clipById('b')!.sourceIn, sec(12));
    h.expectEq(frozen.clipById('b')!.duration, sec(4), 'duration kept');
    h.expectThrows<StateError>(
        () => frozen.setClipReversed('b', true), 'unfreeze');
    final thawed = frozen.setClipFreezeFrame('b', freeze: false);
    h.expectEq(thawed.clipById('b')!.freezeFrame, false);
    h.expectEq(thawed.clipById('b')!.sourceIn, sec(12), 'resumes at instant');
    final text = Timeline(tracks: [
      Track(id: 't', type: TrackType.text, clips: [
        Clip(id: 'x', start: Duration.zero, duration: sec(2), text: 'hi'),
      ]),
    ]);
    h.expectThrows<StateError>(() => text.setClipReversed('x', true));
    h.expectThrows<StateError>(
        () => text.setClipFreezeFrame('x', freeze: true));
  });

  h.test('reversed split/trim keep the shown source window', () {
    // Window 10..14s played backwards: head shows 14, tail shows 10.
    final clip = Clip(
      id: 'r',
      mediaId: 'm',
      start: Duration.zero,
      duration: sec(4),
      sourceIn: sec(10),
      reversed: true,
    );
    final (left, right) = clip.splitAt(sec(1), newClipId: 'r2');
    h.expectEq(left.sourceIn, sec(13), 'left plays 14..13 backwards');
    h.expectEq(left.duration, sec(1));
    h.expectEq(right.sourceIn, sec(10), 'right plays 13..10 backwards');
    h.expectEq(right.duration, sec(3));
    final headTrim = clip.trimStart(sec(1));
    h.expectEq(headTrim.sourceIn, sec(10), 'head trim drops window end');
    h.expectEq(headTrim.duration, sec(3));
    final tailTrim = clip.trimEnd(sec(-1));
    h.expectEq(tailTrim.sourceIn, sec(11), 'tail trim drops window start');
    h.expectEq(tailTrim.duration, sec(3));
    h.expectThrows<ArgumentError>(
        () => clip.trimEnd(sec(11)), 'needs source before the media start');
  });

  h.test('markers rename, jump next/previous', () {
    var t = threeClipTimeline()
        .addMarker(TimelineMarker(id: 'm1', time: sec(2), label: 'Intro'))
        .addMarker(TimelineMarker(id: 'm2', time: sec(8), label: 'Drop'));
    t = t.updateMarker(TimelineMarker(id: 'm1', time: sec(3), label: 'Hook'));
    h.expectEq(t.markers.first.label, 'Hook');
    h.expectEq(t.markers.first.time, sec(3));
    h.expectEq(t.nextMarker(sec(3))!.id, 'm2', 'strictly after');
    h.expectEq(t.previousMarker(sec(3)), null);
    h.expectEq(t.previousMarker(sec(9))!.id, 'm2');
    h.expectEq(t.nextMarker(sec(9)), null);
    h.expectThrows<ArgumentError>(
        () => t.updateMarker(TimelineMarker(id: 'ghost', time: sec(1))));
  });

  h.test('markers follow ripple delete/trim/duplicate', () {
    Timeline marked() => threeClipTimeline()
        .addMarker(TimelineMarker(id: 'before', time: sec(1)))
        .addMarker(TimelineMarker(id: 'inside', time: sec(5)))
        .addMarker(
          TimelineMarker(
            id: 'beat',
            time: sec(9),
            kind: TimelineMarker.kindBeat,
          ),
        )
        .addMarker(TimelineMarker(id: 'after', time: sec(11)));
    // threeClipTimeline: a 0-4, b 4-8, c 8-12 (see fixtures).
    final deleted = marked().removeClip('b', ripple: true);
    h.expectEq(
      deleted.markers.map((m) => '${m.id}@${m.time.inSeconds}').join(','),
      'before@1,beat@5,after@7',
      'inside marker deleted with clip, later markers shift -4s',
    );
    final plainDelete = marked().removeClip('b');
    h.expectEq(plainDelete.markers.length, 4, 'non-ripple keeps markers');
    final dup = marked().duplicateClip('b', 'b2', ripple: true);
    h.expectEq(
      dup.markers.map((m) => '${m.id}@${m.time.inSeconds}').join(','),
      'before@1,inside@5,beat@13,after@15',
      'duplicate shifts markers at/after clip end +4s',
    );
    final trimEnd = marked().trimClipEnd('b', sec(-2), ripple: true);
    h.expectEq(
      trimEnd.markers.map((m) => '${m.id}@${m.time.inSeconds}').join(','),
      'before@1,inside@5,beat@7,after@9',
      'ripple trim-end shifts later markers -2s',
    );
    final trimTailMarker = marked()
        .addMarker(TimelineMarker(id: 'tail', time: sec(7)))
        .trimClipEnd('b', sec(-2), ripple: true);
    h.expectEq(
      trimTailMarker.markers.any((m) => m.id == 'tail'),
      false,
      'marker in trimmed-away tail is deleted',
    );
    final trimStart = marked().trimClipStart('b', sec(1), ripple: true);
    h.expectEq(
      trimStart.markers.map((m) => '${m.id}@${m.time.inSeconds}').join(','),
      'before@1,inside@4,beat@8,after@10',
      'ripple trim-start shifts content markers -1s',
    );
    final trimHeadMarker = marked()
        .addMarker(TimelineMarker(id: 'head', time: sec(4)))
        .trimClipStart('b', sec(1), ripple: true);
    h.expectEq(
      trimHeadMarker.markers.any((m) => m.id == 'head'),
      false,
      'marker in trimmed-away head is deleted',
    );
  });
}
