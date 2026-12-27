import 'package:tongcut_core/tongcut_core.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerCommandsSuite(Harness h) {
  Project baseProject() => Project(
        id: 'p',
        name: 'Base',
        canvas: CanvasSettings.vertical9x16(),
        timeline: threeClipTimeline(),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      );

  h.test('execute / undo / redo chain restores exact states', () {
    final session = EditorSession(baseProject());
    h.expectFalse(session.canUndo);
    h.expectFalse(session.undo());
    h.expectFalse(session.redo());

    session.execute(
        const SplitClipCommand('b', Duration(seconds: 6), newClipId: 'b2'));
    h.expectEq(session.project.timeline.clipCount, 4);
    session.execute(const RemoveClipCommand('a', ripple: true));
    h.expectEq(session.project.timeline.clipCount, 3);
    session.execute(const RenameProjectCommand('Renamed'));
    h.expectEq(session.project.name, 'Renamed');
    h.expectListEq(session.historyLabels,
        ['Split clip', 'Ripple delete clip', 'Rename project']);
    h.expectEq(session.undoLabel, 'Rename project');

    h.expectTrue(session.undo());
    h.expectEq(session.project.name, 'Base');
    h.expectTrue(session.undo());
    h.expectEq(session.project.timeline.clipCount, 4);
    h.expectTrue(session.canRedo);
    h.expectEq(session.redoLabel, 'Ripple delete clip');
    h.expectTrue(session.redo());
    h.expectEq(session.project.timeline.clipCount, 3);
    h.expectTrue(session.undo());
    h.expectTrue(session.undo());
    h.expectEq(session.project.timeline.clipCount, 3);
    h.expectEq(session.project, baseProject(),
        'full undo returns to the exact starting project');
    h.expectFalse(session.canUndo);
  });

  h.test('new edit after undo clears redo stack', () {
    final session = EditorSession(baseProject());
    session.execute(const RenameProjectCommand('One'));
    session.undo();
    h.expectTrue(session.canRedo);
    session.execute(const RenameProjectCommand('Two'));
    h.expectFalse(session.canRedo);
    h.expectEq(session.project.name, 'Two');
    session.undo();
    h.expectEq(session.project.name, 'Base');
  });

  h.test('failed command leaves session untouched', () {
    final session = EditorSession(baseProject());
    session.execute(const RenameProjectCommand('Kept'));
    final revisionBefore = session.revision;
    h.expectThrows<ArgumentError>(() => session.execute(
          const SplitClipCommand('b', Duration(seconds: 4), newClipId: 'x'),
        ));
    h.expectEq(session.project.name, 'Kept');
    h.expectEq(session.revision, revisionBefore);
    h.expectListEq(session.historyLabels, ['Rename project']);
  });

  h.test('no-op command records no history', () {
    final session = EditorSession(baseProject());
    session.execute(const RenameProjectCommand('Base'));
    h.expectFalse(session.canUndo);
    h.expectEq(session.revision, 0);
  });

  h.test('merge-key commands coalesce into one undo step', () {
    final session = EditorSession(baseProject());
    // Simulate a trim drag: three small trims, one undo.
    for (var i = 0; i < 3; i++) {
      session.execute(const TrimClipCommand('c',
          endDelta: const Duration(milliseconds: -100)));
    }
    h.expectListEq(session.historyLabels, ['Trim clip']);
    h.expectEq(session.project.timeline.clipById('c')!.duration, ms(3700));
    session.undo();
    h.expectEq(session.project.timeline.clipById('c')!.duration, sec(4));
    session.redo();
    h.expectEq(session.project.timeline.clipById('c')!.duration, ms(3700));
    // A different command in between breaks coalescing.
    session.execute(const RenameProjectCommand('X'));
    session.execute(const TrimClipCommand('c',
        endDelta: const Duration(milliseconds: -100)));
    h.expectListEq(
        session.historyLabels, ['Trim clip', 'Rename project', 'Trim clip']);
  });

  h.test('transaction groups edits into one undo step', () {
    final session = EditorSession(baseProject());
    session.beginTransaction('Import and arrange');
    session.execute(AddMediaCommand(
      MediaAsset(id: 'media-9', uri: '/x.mp4', kind: MediaKind.video),
    ));
    session.execute(AddClipCommand(
      'a1',
      Clip(
        id: 'music',
        mediaId: 'media-9',
        start: Duration.zero,
        duration: sec(12),
      ),
    ));
    h.expectTrue(session.inTransaction);
    h.expectThrows<StateError>(() => session.undo());
    session.endTransaction();
    h.expectListEq(session.historyLabels, ['Import and arrange']);
    session.undo();
    h.expectEq(session.project, baseProject());
    session.redo();
    h.expectEq(session.project.timeline.clipCount, 4);
  });

  h.test('nested transactions record once; cancel restores', () {
    final session = EditorSession(baseProject());
    session.beginTransaction('Outer');
    session.execute(const RenameProjectCommand('Inner name'));
    session.beginTransaction('Inner');
    session.execute(SetCanvasCommand(CanvasSettings.square1x1()));
    session.endTransaction();
    h.expectTrue(session.inTransaction);
    session.endTransaction();
    h.expectListEq(session.historyLabels, ['Outer']);
    session.undo();
    h.expectEq(session.project, baseProject());

    session.beginTransaction('Discard me');
    session.execute(const RenameProjectCommand('Nope'));
    session.cancelTransaction();
    h.expectEq(session.project.name, 'Base');
    h.expectFalse(session.canUndo);
    h.expectThrows<StateError>(() => session.endTransaction());
    h.expectThrows<StateError>(() => session.cancelTransaction());
  });

  h.test('empty transaction records nothing', () {
    final session = EditorSession(baseProject());
    session.beginTransaction('Nothing');
    session.endTransaction();
    h.expectFalse(session.canUndo);
  });

  h.test('history limit drops oldest entries', () {
    final session = EditorSession(baseProject(), historyLimit: 2);
    session.execute(const RenameProjectCommand('One'));
    session.execute(const RenameProjectCommand('Two'));
    session.execute(const RenameProjectCommand('Three'));
    h.expectListEq(session.historyLabels, ['Rename project', 'Rename project']);
    session.undo();
    h.expectEq(session.project.name, 'Two');
    session.undo();
    h.expectEq(session.project.name, 'One',
        'oldest entry dropped: cannot undo past One');
    h.expectFalse(session.canUndo);
    h.expectThrows<ArgumentError>(
        () => EditorSession(baseProject(), historyLimit: 0));
  });

  h.test('revision bumps on execute, undo and redo', () {
    final session = EditorSession(baseProject());
    h.expectEq(session.revision, 0);
    session.execute(const RenameProjectCommand('A'));
    h.expectEq(session.revision, 1);
    session.undo();
    h.expectEq(session.revision, 2);
    session.redo();
    h.expectEq(session.revision, 3);
  });

  h.test('every concrete command applies and undoes', () {
    final session = EditorSession(baseProject());
    final commands = <Command>[
      AddTrackCommand(Track(id: 't1', type: TrackType.text)),
      AddClipCommand(
        't1',
        Clip(id: 'text-1', start: sec(1), duration: sec(2), text: 'Hi'),
      ),
      const DuplicateClipCommand('text-1', 'text-2',
          atStart: Duration(seconds: 4)),
      const MoveClipCommand('text-2', Duration(seconds: 6)),
      const ReorderClipCommand('t1', 'text-2', 0),
      UpsertKeyframeCommand(
        'a',
        KeyframeProperty.opacity,
        // ignore: prefer_const_constructors - Keyframe validates ranges
        _kf(),
      ),
      const RemoveKeyframeCommand(
          'a', KeyframeProperty.opacity, Duration(seconds: 1)),
      const SetClipSpeedCommand('c', 2),
      AddTransitionCommand(_transition()),
      const RemoveTransitionCommand('tr-x'),
      SetCanvasCommand(CanvasSettings.horizontal16x9()),
      AddMediaCommand(
        MediaAsset(id: 'media-9', uri: '/x.mp4', kind: MediaKind.video),
      ),
      const RemoveClipCommand('text-1'),
      const RemoveTrackCommand('t1'),
      TransformProjectCommand(
        'Custom edit',
        (p) => p.copyWith(fps: 60),
      ),
    ];
    for (final command in commands) {
      session.execute(command);
    }
    h.expectEq(session.project.fps, 60);
    h.expectEq(session.project.canvas.ratio, CanvasRatio.horizontal16x9);
    // Undo everything: exact starting state.
    while (session.undo()) {}
    h.expectEq(session.project, baseProject());
    // Redo everything: exact end state.
    while (session.redo()) {}
    h.expectEq(session.project.fps, 60);
    h.expectEq(session.project.timeline.trackById('t1'), null);
  });
  h.test('timeline-completeness commands undo/redo exactly', () {
    final session = EditorSession(baseProject());
    final commands = <Command>[
      const DuplicateClipCommand('b', 'b-copy', ripple: true),
      const TrimClipCommand('a', endDelta: Duration(seconds: -1), ripple: true),
      const ReplaceClipMediaCommand('b', 'media-new', clipLabel: 'New B'),
      const SetClipReversedCommand('b', true),
      const SetClipFreezeFrameCommand('c',
          freeze: true, atSource: Duration(seconds: 21)),
      AddMarkerCommand(
          TimelineMarker(id: 'm1', time: const Duration(seconds: 2))),
      UpdateMarkerCommand(TimelineMarker(
          id: 'm1', time: const Duration(seconds: 2), label: 'Hook')),
      const RemoveMarkerCommand('m1'),
      const RemoveClipCommand('b-copy', ripple: true),
    ];
    for (final command in commands) {
      session.execute(command);
    }
    final timeline = session.project.timeline;
    h.expectEq(timeline.clipById('b')!.mediaId, 'media-new');
    h.expectEq(timeline.clipById('b')!.reversed, true);
    h.expectEq(timeline.clipById('c')!.freezeFrame, true);
    h.expectEq(timeline.markers.length, 0);
    while (session.undo()) {}
    h.expectEq(session.project, baseProject(), 'undo all = exact start');
    while (session.redo()) {}
    h.expectEq(session.project.timeline.clipById('b')!.reversed, true);
  });
}

Keyframe _kf() => Keyframe(time: const Duration(seconds: 1), value: 0.5);

Transition _transition() => Transition(
      id: 'tr-x',
      fromClipId: 'a',
      toClipId: 'b',
      duration: const Duration(milliseconds: 300),
    );
