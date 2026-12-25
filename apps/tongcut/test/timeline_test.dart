import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/timeline/demo_timeline.dart';
import 'package:tongcut/timeline/timeline_widget.dart';
import 'package:tongcut_core/tongcut_core.dart';

/// S6 timeline widget tests. Demo data at the default 28 px/s:
/// video v1 0-6s, v2 6-11s, v3 11-15s; overlay o1 2-7s;
/// text t1 1-5s, t2 8-12s; audio a1 0-15s. Playhead starts at 3s.
void main() {
  late Timeline latest;
  late String? selected;

  Future<void> pumpTimeline(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    latest = demoTimeline();
    selected = null;
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: TimelineWidget(
            onChanged: (t) => latest = t,
            onSelectionChanged: (id) => selected = id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String status(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('timeline-status'))).data!;

  test('formatTimelineTime', () {
    expect(formatTimelineTime(Duration.zero), '0:00.0');
    expect(formatTimelineTime(const Duration(seconds: 6)), '0:06.0');
    expect(
      formatTimelineTime(const Duration(minutes: 1, milliseconds: 6500)),
      '1:06.5',
    );
  });

  testWidgets('renders 4 demo tracks, clips, honest demo label', (
    tester,
  ) async {
    await pumpTimeline(tester);
    expect(find.byKey(const Key('timeline-widget')), findsOneWidget);
    expect(find.text('demo data · S6'), findsOneWidget);
    for (final label in ['Video', 'Overlay', 'Text', 'Audio']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    for (final id in ['v1', 'v2', 'v3', 'o1', 't1', 't2', 'a1']) {
      expect(find.byKey(Key('clip-$id')), findsOneWidget, reason: id);
    }
    expect(find.text('Demo clip A'), findsOneWidget);
    expect(find.byKey(const Key('playhead')), findsOneWidget);
    expect(find.text('0:03.0'), findsOneWidget);
    expect(status(tester), contains('Demo data'));
  });

  testWidgets('tap selects clip and shows trim handles', (tester) async {
    await pumpTimeline(tester);
    await tester.tap(find.byKey(const Key('clip-v2')));
    await tester.pumpAndSettle();
    expect(selected, 'v2');
    expect(find.byKey(const Key('trim-start-v2')), findsOneWidget);
    expect(find.byKey(const Key('trim-end-v2')), findsOneWidget);
    expect(find.byKey(const Key('trim-start-v1')), findsNothing);
  });

  testWidgets('split at playhead cuts selected clip in two', (tester) async {
    await pumpTimeline(tester);
    await tester.tap(find.byKey(const Key('clip-v1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('split-button')));
    await tester.pumpAndSettle();

    expect(latest.clipCount, 8);
    expect(latest.clipById('v1')!.duration, const Duration(seconds: 3));
    final right = latest.clipById('v1-split-1')!;
    expect(right.start, const Duration(seconds: 3));
    expect(right.duration, const Duration(seconds: 3));
    expect(selected, 'v1-split-1');
    expect(status(tester), contains('Split'));
  });

  testWidgets('split with playhead outside clip is refused honestly', (
    tester,
  ) async {
    await pumpTimeline(tester);
    // Scrub playhead to 10s on the ruler (28 px/s -> 280px).
    final rulerTopLeft = tester.getTopLeft(
      find.byKey(const Key('timeline-ruler')),
    );
    await tester.tapAt(rulerTopLeft + const Offset(280, 12));
    await tester.pumpAndSettle();
    expect(find.text('0:10.0'), findsOneWidget);

    await tester.tap(find.byKey(const Key('clip-v1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('split-button')));
    await tester.pumpAndSettle();
    expect(latest.clipCount, 7);
    expect(status(tester), contains('Move the playhead inside'));
  });

  testWidgets('trim end handle drag shortens clip and snaps to edge', (
    tester,
  ) async {
    await pumpTimeline(tester);
    await tester.tap(find.byKey(const Key('clip-o1')));
    await tester.pumpAndSettle();

    // Drag end handle left 28px = 1s: end 7s -> 6s, snapping to the
    // v1/v2 boundary at 6s. Check the snap indicator mid-drag.
    final handle = find.byKey(const Key('trim-end-o1'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(-28, 0));
    await tester.pump();
    expect(find.byKey(const Key('snap-indicator')), findsOneWidget);
    expect(status(tester), contains('Snapped to 0:06.0'));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(latest.clipById('o1')!.end, const Duration(seconds: 6));
    expect(latest.clipById('o1')!.duration, const Duration(seconds: 4));
    expect(find.byKey(const Key('snap-indicator')), findsNothing);
  });

  testWidgets('trim start handle drag moves clip head', (tester) async {
    await pumpTimeline(tester);
    await tester.tap(find.byKey(const Key('clip-t1')));
    await tester.pumpAndSettle();
    // +28px = +1s: start 1s -> 2s (snaps to overlay start), duration 4->3.
    await tester.drag(
      find.byKey(const Key('trim-start-t1')),
      const Offset(28, 0),
    );
    await tester.pumpAndSettle();
    expect(latest.clipById('t1')!.start, const Duration(seconds: 2));
    expect(latest.clipById('t1')!.duration, const Duration(seconds: 3));
  });

  testWidgets('dragging a clip into a gap moves it', (tester) async {
    await pumpTimeline(tester);
    // v3 11-15s, drag right 28px = 1s into free space.
    await tester.drag(find.byKey(const Key('clip-v3')), const Offset(28, 0));
    await tester.pumpAndSettle();
    expect(latest.clipById('v3')!.start, const Duration(seconds: 12));
    // Snaps to t2's end edge at 12s on the way.
    expect(status(tester), contains('Snapped to 0:12.0'));
  });

  testWidgets('dragging a clip past its neighbour reorders the track', (
    tester,
  ) async {
    await pumpTimeline(tester);
    // v1 centre dragged ~7.1s right crosses v2's centre -> reorder,
    // track repacks back-to-back: v2 0-5, v1 5-11, v3 11-15.
    await tester.drag(find.byKey(const Key('clip-v1')), const Offset(200, 0));
    await tester.pumpAndSettle();
    final video = latest.trackById('track-video')!;
    expect(video.clips.map((c) => c.id), ['v2', 'v1', 'v3']);
    expect(latest.clipById('v2')!.start, Duration.zero);
    expect(latest.clipById('v1')!.start, const Duration(seconds: 5));
    expect(status(tester), contains('Reordered'));
  });

  testWidgets('zoom slider widens clips', (tester) async {
    await pumpTimeline(tester);
    final before = tester.getSize(find.byKey(const Key('clip-v1'))).width;
    expect(before, closeTo(6 * 28, 0.1));
    expect(find.text('28 px/s'), findsOneWidget);

    await tester.drag(
      find.byKey(const Key('zoom-slider')),
      const Offset(160, 0),
    );
    await tester.pumpAndSettle();
    final after = tester.getSize(find.byKey(const Key('clip-v1'))).width;
    expect(after, greaterThan(before));
    expect(find.text('28 px/s'), findsNothing);
  });

  testWidgets('mute and lock toggles; locked track rejects split', (
    tester,
  ) async {
    await pumpTimeline(tester);
    await tester.tap(find.byKey(const Key('mute-track-audio')));
    await tester.pumpAndSettle();
    expect(latest.trackById('track-audio')!.muted, isTrue);
    expect(status(tester), contains('Audio muted'));

    await tester.tap(find.byKey(const Key('lock-track-video')));
    await tester.pumpAndSettle();
    expect(latest.trackById('track-video')!.locked, isTrue);

    await tester.tap(find.byKey(const Key('clip-v1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('split-button')));
    await tester.pumpAndSettle();
    expect(latest.clipCount, 7);
    expect(status(tester), contains('Split rejected'));

    // Unlocking is always allowed.
    await tester.tap(find.byKey(const Key('lock-track-video')));
    await tester.pumpAndSettle();
    expect(latest.trackById('track-video')!.locked, isFalse);
  });

  testWidgets('horizontal scroll reveals later clips at high zoom', (
    tester,
  ) async {
    await pumpTimeline(tester);
    await tester.drag(
      find.byKey(const Key('zoom-slider')),
      const Offset(400, 0),
    );
    await tester.pumpAndSettle();
    // Drag the ruler's empty tail? Scroll via the scroll view itself:
    // fling the audio lane background leftwards is a clip drag, so use
    // the Scrollable position through a drag on the ruler end area
    // beyond the last second label is scrubbing. Instead verify the
    // scroll view is scrollable: max extent > 0 at max zoom.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const Key('timeline-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clip-v3')), findsOneWidget);
  });
}
