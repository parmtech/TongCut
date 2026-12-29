import 'canvas.dart';
import 'clip.dart';
import 'keyframes.dart';
import 'project.dart';
import 'timeline.dart';
import 'track.dart';
import 'transition.dart';

/// One reversible edit. Commands are pure: [apply] maps the current
/// project to the next project or throws, leaving history untouched.
///
/// Undo does not need per-command inverse logic: because the model is
/// immutable, [EditorSession] keeps before/after snapshots. That makes
/// *every* edit reversible by construction — including compound ones —
/// which is the blueprint rule ("har edit reversible").
abstract class Command {
  /// Creates a command.
  const Command();

  /// Human-readable label for undo menus / history UI.
  String get label;

  /// Optional coalescing key: consecutive commands with the same
  /// non-null key merge into one undo step (e.g. dragging a trim
  /// handle fires many trims but undoes as one).
  String? get mergeKey => null;

  /// Applies the edit. Must not mutate [project].
  Project apply(Project project);
}

/// A command defined by a closure — the escape hatch for edits that do
/// not have a dedicated command class yet.
class TransformProjectCommand extends Command {
  /// Creates a command from [transform].
  const TransformProjectCommand(this.label, this.transform, {this.mergeKey});

  @override
  final String label;

  /// The edit itself.
  final Project Function(Project project) transform;

  @override
  final String? mergeKey;

  @override
  Project apply(Project project) => transform(project);
}

/// Base for commands that only change the timeline.
abstract class TimelineCommand extends Command {
  /// Creates a timeline command.
  const TimelineCommand();

  /// Applies the edit to the timeline.
  Timeline applyToTimeline(Timeline timeline);

  @override
  Project apply(Project project) =>
      project.copyWith(timeline: applyToTimeline(project.timeline));
}

/// Adds a track.
class AddTrackCommand extends TimelineCommand {
  /// Creates the command.
  const AddTrackCommand(this.track, {this.index});

  /// Track to add.
  final Track track;

  /// Paint-order index, or null to append on top.
  final int? index;

  @override
  String get label => 'Add ${track.type.name} track';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.addTrack(track, index: index);
}

/// Removes a track and its clips.
class RemoveTrackCommand extends TimelineCommand {
  /// Creates the command.
  const RemoveTrackCommand(this.trackId);

  /// Track to remove.
  final String trackId;

  @override
  String get label => 'Remove track';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.removeTrack(trackId);
}

/// Adds a clip to a track.
class AddClipCommand extends TimelineCommand {
  /// Creates the command.
  const AddClipCommand(this.trackId, this.clip);

  /// Destination track.
  final String trackId;

  /// Clip to add.
  final Clip clip;

  @override
  String get label => 'Add clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.addClip(trackId, clip);
}

/// Removes a clip, optionally rippling later clips left.
class RemoveClipCommand extends TimelineCommand {
  /// Creates the command.
  const RemoveClipCommand(this.clipId, {this.ripple = false});

  /// Clip to remove.
  final String clipId;

  /// Close the gap by shifting later clips on the track.
  final bool ripple;

  @override
  String get label => ripple ? 'Ripple delete clip' : 'Delete clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.removeClip(clipId, ripple: ripple);
}

/// Splits a clip at a timeline time.
class SplitClipCommand extends TimelineCommand {
  /// Creates the command.
  const SplitClipCommand(this.clipId, this.at, {required this.newClipId});

  /// Clip to split.
  final String clipId;

  /// Timeline time of the cut (strictly inside the clip).
  final Duration at;

  /// Id for the right half.
  final String newClipId;

  @override
  String get label => 'Split clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.splitClip(clipId, at, newClipId: newClipId);
}

/// Trims a clip's head or tail by a delta. Coalesces per clip+edge so
/// a drag gesture is one undo step.
class TrimClipCommand extends TimelineCommand {
  /// Creates the command. Exactly one of [startDelta]/[endDelta] is
  /// typically non-zero; both may be applied for a slip-style edit.
  const TrimClipCommand(
    this.clipId, {
    this.startDelta = Duration.zero,
    this.endDelta = Duration.zero,
    this.ripple = false,
  });

  /// Clip to trim.
  final String clipId;

  /// Head movement (positive trims in).
  final Duration startDelta;

  /// Tail movement (positive extends).
  final Duration endDelta;

  /// Shift later clips on the track so adjacency is preserved.
  final bool ripple;

  @override
  String get label => ripple ? 'Ripple trim clip' : 'Trim clip';

  @override
  String get mergeKey => 'trim:$clipId';

  @override
  Timeline applyToTimeline(Timeline timeline) {
    var result = timeline;
    if (startDelta != Duration.zero) {
      result = result.trimClipStart(clipId, startDelta, ripple: ripple);
    }
    if (endDelta != Duration.zero) {
      result = result.trimClipEnd(clipId, endDelta, ripple: ripple);
    }
    return result;
  }
}

/// Moves a clip in time and/or to another same-type track.
class MoveClipCommand extends TimelineCommand {
  /// Creates the command.
  const MoveClipCommand(this.clipId, this.newStart, {this.toTrackId});

  /// Clip to move.
  final String clipId;

  /// New timeline start.
  final Duration newStart;

  /// Destination track, or null to stay.
  final String? toTrackId;

  @override
  String get label => 'Move clip';

  @override
  String get mergeKey => 'move:$clipId';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.moveClip(clipId, newStart, toTrackId: toTrackId);
}

/// Reorders a clip within its track (re-packing the track).
class ReorderClipCommand extends TimelineCommand {
  /// Creates the command.
  const ReorderClipCommand(this.trackId, this.clipId, this.newIndex);

  /// Track containing the clip.
  final String trackId;

  /// Clip to reorder.
  final String clipId;

  /// New position within the track.
  final int newIndex;

  @override
  String get label => 'Reorder clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.reorderClip(trackId, clipId, newIndex);
}

/// Duplicates a clip.
class DuplicateClipCommand extends TimelineCommand {
  /// Creates the command.
  const DuplicateClipCommand(
    this.clipId,
    this.newClipId, {
    this.atStart,
    this.ripple = false,
  });

  /// Clip to duplicate.
  final String clipId;

  /// Id for the copy.
  final String newClipId;

  /// Placement, or null for immediately after the original.
  final Duration? atStart;

  /// Insert after the original, shifting later clips right.
  final bool ripple;

  @override
  String get label => 'Duplicate clip';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.duplicateClip(
    clipId,
    newClipId,
    atStart: atStart,
    ripple: ripple,
  );
}

/// Changes a clip's playback speed.
class SetClipSpeedCommand extends TimelineCommand {
  /// Creates the command.
  const SetClipSpeedCommand(
    this.clipId,
    this.speed, {
    this.keepTimelineDuration = false,
  });

  /// Clip to retime.
  final String clipId;

  /// New speed multiplier.
  final double speed;

  /// Keep timeline length instead of source range.
  final bool keepTimelineDuration;

  @override
  String get label => 'Change speed';

  @override
  String get mergeKey => 'speed:$clipId';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.setClipSpeed(
    clipId,
    speed,
    keepTimelineDuration: keepTimelineDuration,
  );
}

/// Inserts/replaces a keyframe on a clip.
class UpsertKeyframeCommand extends TimelineCommand {
  /// Creates the command.
  const UpsertKeyframeCommand(this.clipId, this.property, this.keyframe);

  /// Clip to animate.
  final String clipId;

  /// Property being keyframed.
  final KeyframeProperty property;

  /// Keyframe to insert/replace.
  final Keyframe keyframe;

  @override
  String get label => 'Set keyframe';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.upsertKeyframe(clipId, property, keyframe);
}

/// Removes a keyframe from a clip.
class RemoveKeyframeCommand extends TimelineCommand {
  /// Creates the command.
  const RemoveKeyframeCommand(this.clipId, this.property, this.time);

  /// Clip to edit.
  final String clipId;

  /// Property whose keyframe is removed.
  final KeyframeProperty property;

  /// Clip-local keyframe time.
  final Duration time;

  @override
  String get label => 'Remove keyframe';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.removeKeyframe(clipId, property, time);
}

/// Adds a transition between adjacent clips.
class AddTransitionCommand extends TimelineCommand {
  /// Creates the command.
  const AddTransitionCommand(this.transition);

  /// Transition to add.
  final Transition transition;

  @override
  String get label => 'Add transition';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.addTransition(transition);
}

/// Removes a transition.
class RemoveTransitionCommand extends TimelineCommand {
  /// Creates the command.
  const RemoveTransitionCommand(this.transitionId);

  /// Transition to remove.
  final String transitionId;

  @override
  String get label => 'Remove transition';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.removeTransition(transitionId);
}

/// Replaces a clip's media, keeping timing/effects.
class ReplaceClipMediaCommand extends TimelineCommand {
  /// Creates the command.
  const ReplaceClipMediaCommand(
    this.clipId,
    this.newMediaId, {
    this.sourceIn,
    this.clipLabel,
  });

  /// Clip whose media changes.
  final String clipId;

  /// New media asset id (null clears media).
  final String? newMediaId;

  /// Optional new source offset.
  final Duration? sourceIn;

  /// Optional new display label.
  final String? clipLabel;

  @override
  String get label => 'Replace clip media';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.replaceClipMedia(
    clipId,
    newMediaId,
    sourceIn: sourceIn,
    label: clipLabel,
  );
}

/// Sets/clears reverse playback on a clip.
class SetClipReversedCommand extends TimelineCommand {
  /// Creates the command.
  const SetClipReversedCommand(this.clipId, this.reversed);

  /// Clip to reverse/un-reverse.
  final String clipId;

  /// New reverse state.
  final bool reversed;

  @override
  String get label => reversed ? 'Reverse clip' : 'Un-reverse clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.setClipReversed(clipId, reversed);
}

/// Freezes/unfreezes a clip on one source frame.
class SetClipFreezeFrameCommand extends TimelineCommand {
  /// Creates the command.
  const SetClipFreezeFrameCommand(
    this.clipId, {
    required this.freeze,
    this.atSource,
  });

  /// Clip to freeze/unfreeze.
  final String clipId;

  /// New freeze state.
  final bool freeze;

  /// Source instant to hold when freezing.
  final Duration? atSource;

  @override
  String get label => freeze ? 'Freeze frame' : 'Unfreeze clip';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.setClipFreezeFrame(clipId, freeze: freeze, atSource: atSource);
}

/// Adds a timeline marker.
class AddMarkerCommand extends TimelineCommand {
  /// Creates the command.
  const AddMarkerCommand(this.marker);

  /// Marker to add.
  final TimelineMarker marker;

  @override
  String get label => 'Add marker';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.addMarker(marker);
}

/// Renames/moves/recolours a timeline marker.
class UpdateMarkerCommand extends TimelineCommand {
  /// Creates the command.
  const UpdateMarkerCommand(this.marker);

  /// Replacement marker (same id).
  final TimelineMarker marker;

  @override
  String get label => 'Edit marker';

  @override
  Timeline applyToTimeline(Timeline timeline) => timeline.updateMarker(marker);
}

/// Removes a timeline marker.
class RemoveMarkerCommand extends TimelineCommand {
  /// Creates the command.
  const RemoveMarkerCommand(this.markerId);

  /// Marker to remove.
  final String markerId;

  @override
  String get label => 'Delete marker';

  @override
  Timeline applyToTimeline(Timeline timeline) =>
      timeline.removeMarker(markerId);
}

/// Renames the project.
class RenameProjectCommand extends Command {
  /// Creates the command.
  const RenameProjectCommand(this.newName);

  /// New project name.
  final String newName;

  @override
  String get label => 'Rename project';

  @override
  Project apply(Project project) => project.copyWith(name: newName);
}

/// Changes the output canvas.
class SetCanvasCommand extends Command {
  /// Creates the command.
  const SetCanvasCommand(this.canvas);

  /// New canvas settings.
  final CanvasSettings canvas;

  @override
  String get label => 'Change canvas';

  @override
  Project apply(Project project) => project.copyWith(canvas: canvas);
}

/// Adds a media asset reference.
class AddMediaCommand extends Command {
  /// Creates the command.
  const AddMediaCommand(this.asset);

  /// Asset to add.
  final MediaAsset asset;

  @override
  String get label => 'Import media';

  @override
  Project apply(Project project) => project.addMedia(asset);
}

/// Relinks one or more media assets to replacement files
/// (slice 11). One command for a whole folder relink, so undo
/// restores every previous reference at once.
class RelinkMediaCommand extends Command {
  /// Creates the command from replacement asset records
  /// (same ids as the assets they replace).
  const RelinkMediaCommand(this.replacements, {this.labelOverride});

  final List<MediaAsset> replacements;
  final String? labelOverride;

  @override
  String get label =>
      labelOverride ??
      (replacements.length == 1
          ? 'Relink media'
          : 'Relink ${replacements.length} media files');

  @override
  Project apply(Project project) {
    var next = project;
    for (final asset in replacements) {
      next = next.replaceMediaAsset(asset);
    }
    return next;
  }
}

class _HistoryEntry {
  _HistoryEntry(this.label, this.before, this.after, this.mergeKey);

  final String label;
  final Project before;
  Project after;
  final String? mergeKey;
}

/// An editing session: current project plus full undo/redo history.
///
/// This is the single mutable object in core — the UI holds one session
/// and rebuilds from [project] after each call. [revision] increases on
/// every state change (including undo/redo) so autosave can tell dirty
/// from saved without diffing projects.
class EditorSession {
  /// Creates a session over [project]. [historyLimit] caps undo depth
  /// (oldest entries drop off); null means unlimited.
  EditorSession(this._project, {this.historyLimit = 200}) {
    if (historyLimit != null && historyLimit! <= 0) {
      throw ArgumentError.value(
        historyLimit,
        'historyLimit',
        'Must be positive or null',
      );
    }
  }

  Project _project;
  final List<_HistoryEntry> _undoStack = [];
  final List<_HistoryEntry> _redoStack = [];
  int _revision = 0;

  // Transaction state: while depth > 0, executes apply immediately but
  // only the outermost end pushes one combined history entry.
  int _transactionDepth = 0;
  Project? _transactionBefore;
  String? _transactionLabel;

  /// Maximum undo entries kept, or null for unlimited.
  final int? historyLimit;

  /// The current project.
  Project get project => _project;

  /// Monotonic counter bumped on every state change.
  int get revision => _revision;

  /// True when [undo] would do something.
  bool get canUndo => _undoStack.isNotEmpty;

  /// True when [redo] would do something.
  bool get canRedo => _redoStack.isNotEmpty;

  /// Label of the edit [undo] would revert, if any.
  String? get undoLabel => canUndo ? _undoStack.last.label : null;

  /// Label of the edit [redo] would reapply, if any.
  String? get redoLabel => canRedo ? _redoStack.last.label : null;

  /// Undo history labels, oldest first.
  List<String> get historyLabels =>
      List.unmodifiable(_undoStack.map((e) => e.label));

  /// Applies [command], records it for undo, and clears the redo stack.
  ///
  /// If the command throws, the session is untouched. If the command
  /// produces an equal project, nothing is recorded. Consecutive
  /// commands sharing a [Command.mergeKey] coalesce into one undo step
  /// (outside transactions).
  Project execute(Command command) {
    final next = command.apply(_project);
    if (next == _project) return _project;
    if (_transactionDepth > 0) {
      _project = next;
      _revision++;
      return _project;
    }
    final mergeKey = command.mergeKey;
    if (mergeKey != null &&
        _undoStack.isNotEmpty &&
        _undoStack.last.mergeKey == mergeKey &&
        _redoStack.isEmpty) {
      _undoStack.last.after = next;
    } else {
      _undoStack.add(_HistoryEntry(command.label, _project, next, mergeKey));
      _trimHistory();
    }
    _redoStack.clear();
    _project = next;
    _revision++;
    return _project;
  }

  /// Reverts the last edit. Returns false when there is nothing to undo.
  bool undo() {
    if (_transactionDepth > 0) {
      throw StateError('Cannot undo inside a transaction');
    }
    if (_undoStack.isEmpty) return false;
    final entry = _undoStack.removeLast();
    _redoStack.add(entry);
    _project = entry.before;
    _revision++;
    return true;
  }

  /// Reapplies the last undone edit. Returns false when nothing to redo.
  bool redo() {
    if (_transactionDepth > 0) {
      throw StateError('Cannot redo inside a transaction');
    }
    if (_redoStack.isEmpty) return false;
    final entry = _redoStack.removeLast();
    _undoStack.add(entry);
    _project = entry.after;
    _revision++;
    return true;
  }

  /// Starts grouping edits into one undo step labelled [label].
  /// Transactions nest; only the outermost [endTransaction] records.
  void beginTransaction(String label) {
    if (_transactionDepth == 0) {
      _transactionBefore = _project;
      _transactionLabel = label;
    }
    _transactionDepth++;
  }

  /// Ends a transaction, recording one combined undo step if the
  /// project changed. Throws [StateError] if none is open.
  void endTransaction() {
    if (_transactionDepth == 0) {
      throw StateError('endTransaction without beginTransaction');
    }
    _transactionDepth--;
    if (_transactionDepth > 0) return;
    final before = _transactionBefore!;
    final label = _transactionLabel!;
    _transactionBefore = null;
    _transactionLabel = null;
    if (_project == before) return;
    _undoStack.add(_HistoryEntry(label, before, _project, null));
    _trimHistory();
    _redoStack.clear();
  }

  /// Abandons the open transaction, restoring the project to its state
  /// at [beginTransaction]. Throws [StateError] if none is open.
  void cancelTransaction() {
    if (_transactionDepth == 0) {
      throw StateError('cancelTransaction without beginTransaction');
    }
    _transactionDepth = 0;
    if (_project != _transactionBefore) {
      _project = _transactionBefore!;
      _revision++;
    }
    _transactionBefore = null;
    _transactionLabel = null;
  }

  /// True while a transaction is open.
  bool get inTransaction => _transactionDepth > 0;

  void _trimHistory() {
    final limit = historyLimit;
    if (limit == null) return;
    while (_undoStack.length > limit) {
      _undoStack.removeAt(0);
    }
  }
}
