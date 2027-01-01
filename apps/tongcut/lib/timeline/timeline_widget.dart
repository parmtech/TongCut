import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_core/tongcut_core.dart';

import '../design/tokens.dart';
import '../editor/audio_depth2.dart' show WaveformPeaks;
import '../editor/desktop_input.dart'
    show BinDragData, StylusPointerInfo, pointerHovers;
import 'demo_timeline.dart';
import '../l10n/app_locale.dart';

/// Formats a timeline position as `m:ss.s` (e.g. `0:06.5`).
String formatTimelineTime(Duration d) {
  final totalTenths = (d.inMilliseconds / 100).round();
  final minutes = totalTenths ~/ 600;
  final seconds = (totalTenths % 600) ~/ 10;
  final tenths = totalTenths % 10;
  return '$minutes:${seconds.toString().padLeft(2, '0')}.$tenths';
}

enum _DragKind { move, trimStart, trimEnd }

/// Multi-track timeline (blueprint S6): video / overlay / text / audio
/// (and any other core track kind) rendered from the real
/// [tongcut_core] model, with horizontal scroll, zoom slider, playhead
/// scrubbing on the ruler, clip selection, split at playhead, trim
/// handles, drag to move/reorder, magnet snapping with a visible snap
/// indicator, and per-track mute/lock header toggles.
///
/// All edits go through [Timeline] operations, so overlap / locked-track
/// rules are the core's, not re-implemented here. Rejected edits leave
/// the timeline unchanged and explain themselves in the status line.
///
/// With no [initialTimeline] the content is [demoTimeline] and is
/// labelled as demo data; the real editor passes its project
/// timeline (controlled mode, see didUpdateWidget).
class TimelineWidget extends StatefulWidget {
  const TimelineWidget({
    super.key,
    this.initialTimeline,
    this.initialPlayhead = const Duration(seconds: 3),
    this.initialPxPerSecond = 28,
    this.onChanged,
    this.onSelectionChanged,
    this.onPlayheadChanged,
    this.initialSelectedClipId,
    this.onDuplicateClip,
    this.onRippleDeleteClip,
    this.onToggleReverse,
    this.onToggleFreeze,
    this.onAddMarker,
    this.onRenameMarker,
    this.onDeleteMarker,
    this.onClipActions,
    this.waveformPeaksByClipId = const {},
    this.waveformStatusByClipId = const {},
    this.pxPerSecond,
    this.onZoomChanged,
    this.onDropBinAsset,
    this.onAddClip,
    this.onDeleteClip,
  });

  /// Defaults to [demoTimeline] when null.
  final Timeline? initialTimeline;
  final Duration initialPlayhead;
  final double initialPxPerSecond;

  /// Called with the new timeline after every accepted edit.
  final ValueChanged<Timeline>? onChanged;
  final ValueChanged<String?>? onSelectionChanged;

  /// Called when the user scrubs the ruler to a new playhead.
  final ValueChanged<Duration>? onPlayheadChanged;

  /// Externally-driven selection (controlled mode): adopted when it
  /// changes between builds, e.g. after import selects the new clip.
  final String? initialSelectedClipId;

  /// Editor-wired clip actions (controller-validated: media bin,
  /// image/curve guards). Null = core timeline ops directly
  /// (demo timeline / widget tests).
  final VoidCallback? onDuplicateClip;
  final VoidCallback? onRippleDeleteClip;
  final VoidCallback? onToggleReverse;
  final VoidCallback? onToggleFreeze;
  final ValueChanged<String>? onAddMarker;
  final void Function(String markerId, String label)? onRenameMarker;
  final ValueChanged<String>? onDeleteMarker;

  /// Opens the editor clip sheet (replace media etc.), if wired.
  final VoidCallback? onClipActions;

  /// Real decoded peaks per clip id (source window already sliced
  /// by the controller), painted inside audio/video clips.
  final Map<String, WaveformPeaks> waveformPeaksByClipId;

  /// Honest per-clip waveform state label while peaks are not
  /// ready ('waveform generating…' / 'waveform unavailable'),
  /// keyed by clip id. Absent = nothing to say (no audio).
  final Map<String, String> waveformStatusByClipId;

  /// Controlled zoom (desktop/tablet keyboard + menu zoom drives
  /// the same value the slider shows). Null = internal state.
  final double? pxPerSecond;
  final ValueChanged<double>? onZoomChanged;

  /// Media-bin drag dropped on a lane: media id, drop time and
  /// the lane's track id. The editor validates kind/lock/overlap
  /// and refuses honestly; null disables the drop target.
  final void Function(String mediaId, Duration at, String trackId)?
  onDropBinAsset;

  /// Slice 19: the "+" at the end of the main (first video) track
  /// opens the media picker. Null hides the button (demo/tests
  /// without an editor behind them).
  final VoidCallback? onAddClip;

  /// Plain (non-ripple) delete of the selected clip, editor-wired
  /// like [onRippleDeleteClip]. Null = core timeline op directly.
  final VoidCallback? onDeleteClip;

  @override
  State<TimelineWidget> createState() => _TimelineWidgetState();
}

class _TimelineWidgetState extends State<TimelineWidget> {
  static const _headerWidth = 112.0;
  static const _rulerHeight = 24.0;
  static const _trackHeight = 38.0;

  /// Main (first video) track is taller, CapCut-style: it is the
  /// track the user edits most; other lanes stay slim.
  static const _mainTrackHeight = 56.0;
  static const _snapThresholdPx = 10.0;
  static const _minPxPerSecond = 8.0;
  static const _maxPxPerSecond = 80.0;

  late Timeline _timeline;
  late Duration _playhead;
  late double _pxPerSecond;
  String? _selectedClipId;
  late String _status;
  Duration? _snapTime;
  int _splitCounter = 0;
  bool _rippleTrim = false;

  // Drag state. Every move is applied to the snapshot taken at pointer
  // down, so a drag is deterministic and never accumulates error.
  _DragKind? _dragKind;
  Timeline? _dragBase;
  Clip? _dragClip;
  bool _scrubbing = false;

  // Slice 8 pointer input: hover position (mouse/stylus/trackpad),
  // palm rejection while a stylus is down, pressure-scaled fine
  // trim, and the lane stack key for bin-drop coordinates.
  Duration? _hoverTime;
  int? _activeStylusPointer;
  double _dragEffectiveDx = 0;
  double _dragLastX = 0;
  final _lanesKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _timeline = widget.initialTimeline ?? demoTimeline();
    _status = widget.initialTimeline == null
        ? 'Demo data — no media imported yet'
        : 'Timeline ready — split, trim, drag to reorder';
    _playhead = widget.initialPlayhead;
    _selectedClipId = widget.initialSelectedClipId;
    _pxPerSecond = (widget.pxPerSecond ?? widget.initialPxPerSecond).clamp(
      _minPxPerSecond,
      _maxPxPerSecond,
    );
  }

  @override
  void didUpdateWidget(TimelineWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Controlled mode (I1): the editor owns the project. Adopt an
    // externally-changed timeline (import / undo / redo / filter)
    // when it differs from what we last emitted; our own drag
    // updates come back identical, so they never reset drag state.
    final incoming = widget.initialTimeline;
    if (incoming != null && incoming != _timeline && _dragKind == null) {
      _timeline = incoming;
      if (_selectedClipId != null &&
          _timeline.clipById(_selectedClipId!) == null) {
        _selectedClipId = null;
      }
    }
    if (widget.pxPerSecond != null &&
        widget.pxPerSecond != oldWidget.pxPerSecond) {
      _pxPerSecond = widget.pxPerSecond!.clamp(
        _minPxPerSecond,
        _maxPxPerSecond,
      );
    }
    if (widget.initialSelectedClipId != oldWidget.initialSelectedClipId) {
      _selectedClipId = widget.initialSelectedClipId;
    }
    if (widget.initialPlayhead != oldWidget.initialPlayhead &&
        widget.initialPlayhead != _playhead &&
        !_scrubbing) {
      _playhead = widget.initialPlayhead;
    }
  }

  double _x(Duration d) => d.inMicroseconds / 1e6 * _pxPerSecond;

  Duration _durationForPx(double px) =>
      Duration(microseconds: (px / _pxPerSecond * 1e6).round());

  void _apply(Timeline next, String status) {
    setState(() {
      _timeline = next;
      _status = status;
    });
    widget.onChanged?.call(next);
  }

  void _select(String? clipId) {
    setState(() => _selectedClipId = clipId);
    widget.onSelectionChanged?.call(clipId);
  }

  // --- split -------------------------------------------------------------

  void _splitAtPlayhead() {
    final id = _selectedClipId;
    final clip = id == null ? null : _timeline.clipById(id);
    if (clip == null) {
      setState(() => _status = 'Select a clip, then split at the playhead');
      return;
    }
    if (_playhead <= clip.start || _playhead >= clip.end) {
      setState(
        () => _status = 'Move the playhead inside "${clip.label}" to split it',
      );
      return;
    }
    String newId;
    do {
      _splitCounter++;
      newId = '${clip.id}-split-$_splitCounter';
    } while (_timeline.clipById(newId) != null);
    try {
      final next = _timeline.splitClip(clip.id, _playhead, newClipId: newId);
      _apply(next, 'Split "${clip.label}" at ${formatTimelineTime(_playhead)}');
      _select(newId);
    } on ArgumentError catch (e) {
      setState(() => _status = 'Split rejected: ${e.message}');
    } on StateError catch (e) {
      setState(() => _status = 'Split rejected: ${e.message}');
    }
  }

  // --- clip actions (duplicate / ripple delete / reverse / freeze) ------

  Clip? get _selected =>
      _selectedClipId == null ? null : _timeline.clipById(_selectedClipId!);

  void _runCore(Timeline Function() op, String okStatus) {
    try {
      _apply(op(), okStatus);
    } on ArgumentError catch (e) {
      setState(() => _status = 'Edit rejected: ${e.message}');
    } on StateError catch (e) {
      setState(() => _status = 'Edit rejected: ${e.message}');
    }
  }

  void _duplicate() {
    final clip = _selected;
    if (clip == null) {
      setState(() => _status = 'Select a clip to duplicate');
      return;
    }
    if (widget.onDuplicateClip != null) {
      widget.onDuplicateClip!();
      return;
    }
    var n = 1;
    while (_timeline.clipById('${clip.id}-copy-$n') != null) {
      n++;
    }
    final newId = '${clip.id}-copy-$n';
    _runCore(
      () => _timeline.duplicateClip(clip.id, newId, ripple: true),
      'Duplicated "${clip.label}" (following clips shifted right)',
    );
    if (_timeline.clipById(newId) != null) _select(newId);
  }

  void _rippleDelete() {
    final clip = _selected;
    if (clip == null) {
      setState(() => _status = 'Select a clip to ripple-delete');
      return;
    }
    if (widget.onRippleDeleteClip != null) {
      widget.onRippleDeleteClip!();
      return;
    }
    _runCore(
      () => _timeline.removeClip(clip.id, ripple: true),
      'Ripple-deleted "${clip.label}" (gap closed)',
    );
  }

  void _delete() {
    final clip = _selected;
    if (clip == null) {
      setState(() => _status = 'Select a clip to delete');
      return;
    }
    if (widget.onDeleteClip != null) {
      widget.onDeleteClip!();
      return;
    }
    _runCore(
      () => _timeline.removeClip(clip.id),
      'Deleted "${clip.label}" (gap left)',
    );
  }

  /// Height of [track]'s lane: the main (first video) track is
  /// taller; every other lane is slim (slice 19).
  double _heightFor(Track track) =>
      identical(track, _mainTrack) ? _mainTrackHeight : _trackHeight;

  Track? get _mainTrack {
    for (final track in _timeline.tracks) {
      if (track.type == TrackType.video) return track;
    }
    return null;
  }

  double get _tracksHeight =>
      _timeline.tracks.fold(0.0, (sum, t) => sum + _heightFor(t));

  void _toggleReverse() {
    final clip = _selected;
    if (clip == null) {
      setState(() => _status = 'Select a clip to reverse');
      return;
    }
    if (widget.onToggleReverse != null) {
      widget.onToggleReverse!();
      return;
    }
    _runCore(
      () => _timeline.setClipReversed(clip.id, !clip.reversed),
      clip.reversed
          ? '"${clip.label}" plays forwards again'
          : '"${clip.label}" reversed',
    );
  }

  void _toggleFreeze() {
    final clip = _selected;
    if (clip == null) {
      setState(() => _status = 'Select a clip to freeze');
      return;
    }
    if (widget.onToggleFreeze != null) {
      widget.onToggleFreeze!();
      return;
    }
    if (!clip.freezeFrame &&
        (_playhead < clip.start || _playhead >= clip.end)) {
      setState(
        () => _status =
            'Move the playhead inside "${clip.label}" to freeze that frame',
      );
      return;
    }
    final local = _playhead - clip.start;
    final atSource = clip.freezeFrame
        ? clip.sourceIn
        : clip.reversed
        ? clip.sourceIn +
              clip.sourceDuration -
              Duration(
                microseconds: (local.inMicroseconds * clip.speed).round(),
              )
        : clip.sourceIn +
              Duration(
                microseconds: (local.inMicroseconds * clip.speed).round(),
              );
    _runCore(
      () => _timeline.setClipFreezeFrame(
        clip.id,
        freeze: !clip.freezeFrame,
        atSource: atSource,
      ),
      clip.freezeFrame
          ? '"${clip.label}" unfrozen'
          : 'Froze "${clip.label}" on the playhead frame',
    );
  }

  // --- markers ------------------------------------------------------------

  Future<void> _addMarker() async {
    final label = await _markerNameDialog(
      title: context.t('Add marker at {0}', [formatTimelineTime(_playhead)]),
      initial: 'Marker ${_timeline.markers.length + 1}',
    );
    if (label == null || !mounted) return;
    if (widget.onAddMarker != null) {
      widget.onAddMarker!(label);
      return;
    }
    var n = _timeline.markers.length + 1;
    while (_timeline.markers.any((m) => m.id == 'marker-$n')) {
      n++;
    }
    _runCore(
      () => _timeline.addMarker(
        TimelineMarker(id: 'marker-$n', time: _playhead, label: label),
      ),
      'Marker "$label" added at ${formatTimelineTime(_playhead)}',
    );
  }

  Future<void> _editMarker(TimelineMarker marker) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) {
        final field = TextEditingController(text: marker.label);
        return AlertDialog(
          title: Text(
            context.t('Marker at {0}', [formatTimelineTime(marker.time)]),
            style: TcType.title,
          ),
          content: TextField(
            key: const Key('marker-name-field'),
            controller: field,
            autofocus: true,
            decoration: InputDecoration(labelText: context.t('Marker name')),
          ),
          actions: [
            TextButton(
              key: const Key('marker-delete'),
              onPressed: () => Navigator.of(context).pop('delete'),
              child: Text(context.t('Delete')),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.t('Cancel')),
            ),
            FilledButton(
              key: const Key('marker-save'),
              onPressed: () =>
                  Navigator.of(context).pop('save:${field.text.trim()}'),
              child: Text(context.t('Save')),
            ),
          ],
        );
      },
    );
    if (result == null || !mounted) return;
    if (result == 'delete') {
      if (widget.onDeleteMarker != null) {
        widget.onDeleteMarker!(marker.id);
      } else {
        _runCore(
          () => _timeline.removeMarker(marker.id),
          'Marker "${marker.label}" deleted',
        );
      }
      return;
    }
    final label = result.substring('save:'.length);
    if (label.isEmpty) {
      setState(() => _status = 'Marker name must not be empty');
      return;
    }
    if (widget.onRenameMarker != null) {
      widget.onRenameMarker!(marker.id, label);
    } else {
      _runCore(
        () => _timeline.updateMarker(marker.copyWith(label: label)),
        'Marker renamed to "$label"',
      );
    }
  }

  Future<String?> _markerNameDialog({
    required String title,
    required String initial,
  }) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) {
        final field = TextEditingController(text: initial);
        return AlertDialog(
          title: Text(context.tKnown(title), style: TcType.title),
          content: TextField(
            key: const Key('marker-name-field'),
            controller: field,
            autofocus: true,
            decoration: InputDecoration(labelText: context.t('Marker name')),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.t('Cancel')),
            ),
            FilledButton(
              key: const Key('marker-save'),
              onPressed: () => Navigator.of(context).pop(field.text.trim()),
              child: Text(context.t('Add')),
            ),
          ],
        );
      },
    );
    if (result == null || result.isEmpty) return null;
    return result;
  }

  void _jumpMarker({required bool next}) {
    if (_timeline.markers.isEmpty) {
      setState(() => _status = 'No markers yet — add one at the playhead');
      return;
    }
    final marker = next
        ? _timeline.nextMarker(_playhead) ?? _timeline.markers.first
        : _timeline.previousMarker(_playhead) ?? _timeline.markers.last;
    setState(() {
      _playhead = marker.time;
      _status =
          'Marker "${marker.label}" at '
          '${formatTimelineTime(marker.time)}';
    });
    widget.onPlayheadChanged?.call(marker.time);
  }

  // --- snapping ----------------------------------------------------------

  /// Snaps [candidate] (an edge time) to the playhead or any clip edge
  /// from the drag snapshot within [_snapThresholdPx]. Returns the
  /// snapped time and records it for the indicator, or null.
  Duration? _snap(Duration candidate) {
    final base = _dragBase ?? _timeline;
    final threshold = _durationForPx(_snapThresholdPx);
    Duration? best;
    var bestDistance = threshold;
    for (final point in [...base.snapPoints, _playhead]) {
      final distance = (point - candidate).abs();
      if (distance <= bestDistance) {
        best = point;
        bestDistance = distance;
      }
    }
    return best;
  }

  // --- clip dragging (move / reorder / trim) -----------------------------
  // Raw pointer events, not gesture recognizers: a horizontal drag on a
  // clip must not fight the horizontal scroll view for the gesture
  // arena. While dragging, scrolling is disabled via physics.

  /// Palm rejection: while a stylus pointer is down, touch
  /// pointers landing on the timeline are ignored (the palm
  /// resting beside the Pencil must not move clips).
  bool _palmRejected(PointerDownEvent event) =>
      _activeStylusPointer != null &&
      event.kind == PointerDeviceKind.touch &&
      event.pointer != _activeStylusPointer;

  void _dragDown(_DragKind kind, Clip clip, PointerDownEvent event) {
    if (_palmRejected(event)) return;
    final stylus = StylusPointerInfo.fromEvent(event);
    _select(clip.id);
    if (stylus.barrelButtonDown && widget.onClipActions != null) {
      // Pencil/S Pen barrel button = clip actions, no drag.
      setState(() => _status = 'Stylus barrel button: clip actions');
      widget.onClipActions!();
      return;
    }
    if (stylus.isStylus) _activeStylusPointer = event.pointer;
    setState(() {
      _dragKind = kind;
      _dragBase = _timeline;
      _dragClip = clip;
      _dragLastX = event.position.dx;
      _dragEffectiveDx = 0;
      _snapTime = null;
      if (stylus.isStylus) {
        _status = '${stylus.describe} — light pressure trims finely';
      }
    });
  }

  void _dragMove(PointerMoveEvent event) {
    final kind = _dragKind;
    final base = _dragBase;
    final clip = _dragClip;
    if (kind == null || base == null || clip == null) return;
    // Pressure-scaled delta: light stylus pressure accumulates at
    // quarter speed (fine trim); touch/mouse/firm stylus is 1:1,
    // identical to the pre-slice-8 absolute delta.
    final scale = StylusPointerInfo.fromEvent(event).dragScale;
    _dragEffectiveDx += (event.position.dx - _dragLastX) * scale;
    _dragLastX = event.position.dx;
    final delta = _durationForPx(_dragEffectiveDx);

    try {
      switch (kind) {
        case _DragKind.move:
          var desired = clip.start + delta;
          if (desired.isNegative) desired = Duration.zero;
          // Snap by either edge, whichever is closer.
          final snapStart = _snap(desired);
          final snapEnd = _snap(desired + clip.duration);
          Duration? snappedAt;
          if (snapStart != null &&
              (snapEnd == null ||
                  (snapStart - desired).abs() <=
                      (snapEnd - (desired + clip.duration)).abs())) {
            desired = snapStart;
            snappedAt = snapStart;
          } else if (snapEnd != null) {
            desired = snapEnd - clip.duration;
            if (desired.isNegative) desired = Duration.zero;
            snappedAt = snapEnd;
          }
          try {
            final next = base.moveClip(clip.id, desired);
            setState(() => _snapTime = snappedAt);
            _apply(
              next,
              snappedAt != null
                  ? 'Snapped to ${formatTimelineTime(snappedAt)}'
                  : 'Moved "${clip.label}" to ${formatTimelineTime(desired)}',
            );
          } on ArgumentError {
            // Blocked by a neighbour: if the dragged centre crossed a
            // neighbour's centre, this is a reorder, not a move.
            final located = base.locateClip(clip.id);
            if (located == null) rethrow;
            final track = located.$1;
            final centre = desired + clip.duration ~/ 2;
            var newIndex = 0;
            for (final other in track.clips) {
              if (other.id == clip.id) continue;
              if (other.start + other.duration ~/ 2 < centre) newIndex++;
            }
            final oldIndex = track.clips.indexWhere((c) => c.id == clip.id);
            if (newIndex == oldIndex) rethrow;
            final next = base.reorderClip(track.id, clip.id, newIndex);
            setState(() => _snapTime = null);
            _apply(
              next,
              'Reordered "${clip.label}" to position ${newIndex + 1}',
            );
          }
        case _DragKind.trimStart:
          var newStart = clip.start + delta;
          if (newStart.isNegative) newStart = Duration.zero;
          final snapped = _snap(newStart);
          if (snapped != null) newStart = snapped;
          final next = base.trimClipStart(
            clip.id,
            newStart - clip.start,
            ripple: _rippleTrim,
          );
          setState(() => _snapTime = snapped);
          _apply(
            next,
            snapped != null
                ? 'Snapped to ${formatTimelineTime(snapped)}'
                : 'Trimmed start of "${clip.label}" to '
                      '${formatTimelineTime(newStart)}',
          );
        case _DragKind.trimEnd:
          var newEnd = clip.end + delta;
          final snapped = _snap(newEnd);
          if (snapped != null) newEnd = snapped;
          final next = base.trimClipEnd(
            clip.id,
            newEnd - clip.end,
            ripple: _rippleTrim,
          );
          setState(() => _snapTime = snapped);
          _apply(
            next,
            snapped != null
                ? 'Snapped to ${formatTimelineTime(snapped)}'
                : 'Trimmed end of "${clip.label}" to '
                      '${formatTimelineTime(newEnd)}',
          );
      }
    } on ArgumentError catch (e) {
      setState(() {
        _snapTime = null;
        _status = 'Edit rejected: ${e.message}';
      });
    } on StateError catch (e) {
      setState(() {
        _snapTime = null;
        _status = 'Edit rejected: ${e.message}';
      });
    }
  }

  void _dragEnd([PointerEvent? event]) {
    if (event == null || event.pointer == _activeStylusPointer) {
      _activeStylusPointer = null;
    }
    setState(() {
      _dragKind = null;
      _dragBase = null;
      _dragClip = null;
      _snapTime = null;
      _dragEffectiveDx = 0;
    });
  }

  void _hoverAt(double localX) {
    var time = _durationForPx(localX);
    if (time.isNegative) time = Duration.zero;
    if (time > _timeline.duration) time = _timeline.duration;
    if (time != _hoverTime) setState(() => _hoverTime = time);
  }

  // --- track header toggles ----------------------------------------------

  void _toggleMute(Track track) {
    final next = _timeline.updateTrack(track.copyWith(muted: !track.muted));
    _apply(next, '${track.name} ${track.muted ? 'unmuted' : 'muted'}');
  }

  void _toggleLock(Track track) {
    final next = _timeline.updateTrack(track.copyWith(locked: !track.locked));
    _apply(next, '${track.name} ${track.locked ? 'unlocked' : 'locked'}');
  }

  // --- build ---------------------------------------------------------------

  static (IconData, Color) _trackStyle(TrackType type) => switch (type) {
    TrackType.video => (Icons.movie_outlined, TcColors.trackVideo),
    TrackType.overlay => (Icons.layers_outlined, TcColors.trackOverlay),
    TrackType.text => (Icons.text_fields, TcColors.trackText),
    TrackType.sticker => (Icons.emoji_emotions_outlined, TcColors.trackSticker),
    TrackType.audio => (Icons.audiotrack_outlined, TcColors.trackAudio),
    TrackType.caption => (Icons.closed_caption_outlined, TcColors.trackCaption),
    TrackType.effect => (Icons.auto_awesome_outlined, TcColors.trackEffect),
  };

  @override
  Widget build(BuildContext context) {
    final totalSeconds = (_timeline.duration.inMicroseconds / 1e6).ceil();
    final contentWidth =
        _x(_timeline.duration) +
        _pxPerSecond * 2 +
        (widget.onAddClip == null ? 0 : 56);
    final tracksHeight = _tracksHeight;

    return Container(
      key: const Key('timeline-widget'),
      color: TcColors.carbon700,
      padding: const EdgeInsets.symmetric(vertical: TcSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.md),
            child: Row(
              children: [
                Text(
                  formatTimelineTime(_playhead),
                  key: const Key('playhead-time'),
                  style: TcType.label,
                ),
                if (widget.initialTimeline == null) ...[
                  const SizedBox(width: TcSpacing.sm),
                  Chip(
                    label: Text(context.t('demo data')),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
                if (_hoverTime != null) ...[
                  const SizedBox(width: TcSpacing.sm),
                  Text(
                    context.t('hover {0}', [formatTimelineTime(_hoverTime!)]),
                    key: const Key('hover-time'),
                    style: TcType.caption,
                  ),
                ],
                const Spacer(),
                IconButton(
                  key: const Key('add-marker-button'),
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  tooltip: context.t('Marker'),
                  icon: const Icon(Icons.bookmark_add_outlined),
                  onPressed: _addMarker,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.md),
            child: Row(
              children: [
                const Icon(
                  Icons.zoom_out,
                  size: 18,
                  color: TcColors.textSecondary,
                ),
                Expanded(
                  child: Slider(
                    key: const Key('zoom-slider'),
                    min: _minPxPerSecond,
                    max: _maxPxPerSecond,
                    value: _pxPerSecond,
                    label: context.t('{0} px/s', [_pxPerSecond.round()]),
                    onChanged: (v) {
                      setState(() => _pxPerSecond = v);
                      widget.onZoomChanged?.call(v);
                    },
                  ),
                ),
                const Icon(
                  Icons.zoom_in,
                  size: 18,
                  color: TcColors.textSecondary,
                ),
                const SizedBox(width: TcSpacing.sm),
                Text(
                  context.t('{0} px/s', [_pxPerSecond.round()]),
                  key: const Key('zoom-label'),
                  style: TcType.caption,
                ),
              ],
            ),
          ),
          _actionRow(),
          if (_timeline.markers.isNotEmpty) _markerRow(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Fixed track headers (do not scroll horizontally).
              SizedBox(
                width: _headerWidth,
                child: Column(
                  children: [
                    const SizedBox(height: _rulerHeight),
                    for (final track in _timeline.tracks) _trackHeader(track),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const Key('timeline-scroll'),
                  scrollDirection: Axis.horizontal,
                  physics: (_dragKind != null || _scrubbing)
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  child: SizedBox(
                    width: contentWidth,
                    child: DragTarget<BinDragData>(
                      key: const Key('timeline-drop-target'),
                      onWillAcceptWithDetails: (details) =>
                          widget.onDropBinAsset != null,
                      onAcceptWithDetails: (details) {
                        final box =
                            _lanesKey.currentContext?.findRenderObject()
                                as RenderBox?;
                        if (box == null || widget.onDropBinAsset == null) {
                          return;
                        }
                        final local = box.globalToLocal(details.offset);
                        var at = _durationForPx(local.dx);
                        if (at.isNegative) at = Duration.zero;
                        var laneIndex = _timeline.tracks.length - 1;
                        var laneTop = _rulerHeight;
                        for (var i = 0; i < _timeline.tracks.length; i++) {
                          final h = _heightFor(_timeline.tracks[i]);
                          if (local.dy < laneTop + h) {
                            laneIndex = i;
                            break;
                          }
                          laneTop += h;
                        }
                        widget.onDropBinAsset!(
                          details.data.mediaId,
                          at,
                          _timeline.tracks[laneIndex].id,
                        );
                      },
                      builder: (context, candidates, rejected) => Listener(
                        onPointerHover: (event) {
                          if (pointerHovers(event)) {
                            _hoverAt(event.localPosition.dx);
                          }
                        },
                        child: MouseRegion(
                          onExit: (_) => setState(() => _hoverTime = null),
                          child: Stack(
                            key: _lanesKey,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _ruler(totalSeconds, contentWidth),
                                  for (final track in _timeline.tracks)
                                    _trackLane(track, contentWidth),
                                ],
                              ),
                              if (_snapTime != null)
                                Positioned(
                                  left: _x(_snapTime!),
                                  top: 0,
                                  height: _rulerHeight + tracksHeight,
                                  child: Container(
                                    key: const Key('snap-indicator'),
                                    width: 2,
                                    color: TcColors.textPrimary,
                                  ),
                                ),
                              Positioned(
                                left: _x(_playhead),
                                top: 0,
                                height: _rulerHeight + tracksHeight,
                                child: IgnorePointer(
                                  child: Container(
                                    key: const Key('playhead'),
                                    width: 2,
                                    color: TcColors.matteLemon,
                                  ),
                                ),
                              ),
                              if (_hoverTime != null)
                                Positioned(
                                  left: _x(_hoverTime!),
                                  top: 0,
                                  height: _rulerHeight + tracksHeight,
                                  child: IgnorePointer(
                                    child: Container(
                                      key: const Key('hover-line'),
                                      width: 1,
                                      color: TcColors.textSecondary,
                                    ),
                                  ),
                                ),
                              if (candidates.isNotEmpty)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: Container(
                                      key: const Key('timeline-drop-highlight'),
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: TcColors.matteLemon,
                                          width: 2,
                                        ),
                                        color: TcColors.matteLemon.withValues(
                                          alpha: 0.08,
                                        ),
                                      ),
                                      alignment: Alignment.topLeft,
                                      child: Padding(
                                        padding: EdgeInsets.all(TcSpacing.xs),
                                        child: Text(
                                          context.t(
                                            'Drop to place on this lane',
                                          ),
                                          style: TcType.label,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TcSpacing.md,
              TcSpacing.xs,
              TcSpacing.md,
              0,
            ),
            child: Text(
              context.tStrict(_status),
              key: const Key('timeline-status'),
              style: TcType.caption,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// One contextual clip action: icon-first, tiny label, small
  /// footprint (slice 19 — no more huge permanent buttons).
  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool selected = false,
  }) {
    final color = selected ? TcColors.matteLemon : TcColors.textPrimary;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(TcRadius.sm),
      onTap: onPressed,
      child: SizedBox(
        width: 60,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 2),
            Text(
              context.tKnown(label),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TcType.caption.copyWith(fontSize: 10, color: color),
            ),
          ],
        ),
      ),
    );
  }

  /// Contextual clip toolbar: shown only while a clip is
  /// selected (split/trim/duplicate/delete live here, not as
  /// permanent chrome). Trim itself is the clip's edge handles.
  Widget _actionRow() {
    final clip = _selected;
    if (clip == null) return const SizedBox.shrink();
    return Container(
      key: const Key('clip-toolbar'),
      height: 52,
      color: TcColors.carbon600,
      child: ListView(
        key: const Key('timeline-actions'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
        children: [
          _actionButton(
            key: const Key('split-button'),
            icon: Icons.content_cut,
            label: context.t('Split'),
            onPressed: _splitAtPlayhead,
          ),
          _actionButton(
            key: const Key('duplicate-button'),
            icon: Icons.content_copy,
            label: context.t('Duplicate'),
            onPressed: _duplicate,
          ),
          _actionButton(
            key: const Key('delete-button'),
            icon: Icons.delete_outline,
            label: context.t('Delete'),
            onPressed: _delete,
          ),
          _actionButton(
            key: const Key('ripple-delete-button'),
            icon: Icons.delete_sweep_outlined,
            label: context.t('Ripple delete'),
            onPressed: _rippleDelete,
          ),
          _actionButton(
            key: const Key('ripple-trim-toggle'),
            icon: Icons.waves,
            label: _rippleTrim ? 'Ripple trim on' : 'Ripple trim',
            selected: _rippleTrim,
            onPressed: () => setState(() {
              _rippleTrim = !_rippleTrim;
              _status = _rippleTrim
                  ? 'Ripple trim on: trimming shifts following clips'
                  : 'Ripple trim off: trimming leaves gaps';
            }),
          ),
          _actionButton(
            key: const Key('reverse-button'),
            icon: Icons.swap_horiz,
            label: clip.reversed ? 'Un-reverse' : 'Reverse',
            selected: clip.reversed,
            onPressed: _toggleReverse,
          ),
          _actionButton(
            key: const Key('freeze-button'),
            icon: Icons.ac_unit,
            label: clip.freezeFrame ? 'Unfreeze' : 'Freeze',
            selected: clip.freezeFrame,
            onPressed: _toggleFreeze,
          ),
          if (widget.onClipActions != null)
            _actionButton(
              key: const Key('clip-actions-button'),
              icon: Icons.tune,
              label: context.t('Clip'),
              onPressed: widget.onClipActions!,
            ),
        ],
      ),
    );
  }

  Widget _markerRow() {
    return SizedBox(
      height: 44,
      child: ListView(
        key: const Key('marker-row'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: TcSpacing.md),
        children: [
          // MergeSemantics: the compact button's tooltip alone
          // did not surface as a semantics label in traversal
          // tests (slice D), leaving an unlabelled tappable node.
          MergeSemantics(
            child: Semantics(
              button: true,
              label: context.t('Prev marker'),
              child: IconButton(
                key: const Key('prev-marker-button'),
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                tooltip: context.t('Prev marker'),
                icon: const Icon(Icons.skip_previous),
                onPressed: () => _jumpMarker(next: false),
              ),
            ),
          ),
          // MergeSemantics: the compact button's tooltip alone
          // did not surface as a semantics label in traversal
          // tests (slice D), leaving an unlabelled tappable node.
          MergeSemantics(
            child: Semantics(
              button: true,
              label: context.t('Next marker'),
              child: IconButton(
                key: const Key('next-marker-button'),
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                tooltip: context.t('Next marker'),
                icon: const Icon(Icons.skip_next),
                onPressed: () => _jumpMarker(next: true),
              ),
            ),
          ),
          for (final marker in _timeline.markers)
            Padding(
              padding: const EdgeInsets.only(right: TcSpacing.xs),
              child: InputChip(
                key: Key('marker-${marker.id}'),
                avatar: Icon(
                  marker.isBeat ? Icons.music_note : Icons.bookmark,
                  size: 14,
                  color: marker.isBeat ? const Color(0xFF4ECDC4) : null,
                ),
                label: Text(
                  '${marker.label} ${formatTimelineTime(marker.time)}',
                ),
                onPressed: () {
                  setState(() {
                    _playhead = marker.time;
                    _status =
                        'Marker "${marker.label}" at '
                        '${formatTimelineTime(marker.time)}';
                  });
                  widget.onPlayheadChanged?.call(marker.time);
                },
                onDeleted: () => _editMarker(marker),
                deleteIcon: const Icon(Icons.edit, size: 14),
                deleteButtonTooltipMessage: context.t(
                  'Rename or delete marker',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _trackHeader(Track track) {
    final (icon, _) = _trackStyle(track.type);
    return SizedBox(
      height: _heightFor(track),
      child: Row(
        children: [
          const SizedBox(width: TcSpacing.sm),
          Icon(icon, size: 16, color: TcColors.textSecondary),
          const SizedBox(width: TcSpacing.xs),
          Expanded(
            child: Text(
              track.name.isEmpty ? track.type.name : track.name,
              style: TcType.label,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            key: Key('mute-${track.id}'),
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            style: IconButton.styleFrom(
              minimumSize: const Size(28, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            tooltip: track.muted
                ? context.t('Unmute {0}', [track.name])
                : context.t('Mute {0}', [track.name]),
            icon: Icon(
              track.muted ? Icons.volume_off : Icons.volume_up_outlined,
              color: track.muted ? TcColors.matteLemon : TcColors.textSecondary,
            ),
            onPressed: () => _toggleMute(track),
          ),
          IconButton(
            key: Key('lock-${track.id}'),
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            style: IconButton.styleFrom(
              minimumSize: const Size(28, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            tooltip: track.locked
                ? context.t('Unlock {0}', [track.name])
                : context.t('Lock {0}', [track.name]),
            icon: Icon(
              track.locked ? Icons.lock : Icons.lock_open_outlined,
              color: track.locked
                  ? TcColors.matteLemon
                  : TcColors.textSecondary,
            ),
            onPressed: () => _toggleLock(track),
          ),
        ],
      ),
    );
  }

  Widget _ruler(int totalSeconds, double width) {
    return Listener(
      key: const Key('timeline-ruler'),
      behavior: HitTestBehavior.opaque,
      onPointerHover: (event) {
        if (pointerHovers(event)) _hoverAt(event.localPosition.dx);
      },
      onPointerDown: (event) {
        if (_palmRejected(event)) return;
        if (StylusPointerInfo.fromEvent(event).isStylus) {
          _activeStylusPointer = event.pointer;
        }
        setState(() => _scrubbing = true);
        _scrubTo(event.localPosition.dx);
      },
      onPointerMove: (event) => _scrubTo(event.localPosition.dx),
      onPointerUp: (event) {
        if (event.pointer == _activeStylusPointer) {
          _activeStylusPointer = null;
        }
        setState(() => _scrubbing = false);
      },
      onPointerCancel: (event) {
        if (event.pointer == _activeStylusPointer) {
          _activeStylusPointer = null;
        }
        setState(() => _scrubbing = false);
      },
      child: SizedBox(
        width: width,
        height: _rulerHeight,
        child: Stack(
          children: [
            for (var s = 0; s <= totalSeconds; s++)
              Positioned(
                left: s * _pxPerSecond,
                top: 4,
                child: Text(context.t('{0}s', [s]), style: TcType.caption),
              ),
            for (final marker in _timeline.markers)
              Positioned(
                left: _x(marker.time),
                top: 0,
                child: Semantics(
                  label: context.t('{0} {1} at {2}', [
                    marker.isBeat
                        ? context.t('Beat marker')
                        : context.t('Marker'),
                    marker.label,
                    formatTimelineTime(marker.time),
                  ]),
                  child: Container(
                    key: Key('marker-tick-${marker.id}'),
                    width: 2,
                    height: _rulerHeight,
                    color: Color(marker.colorArgb),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _scrubTo(double localX) {
    var time = _durationForPx(localX);
    if (time.isNegative) time = Duration.zero;
    if (time > _timeline.duration) time = _timeline.duration;
    setState(() => _playhead = time);
    widget.onPlayheadChanged?.call(time);
  }

  Widget _trackLane(Track track, double width) {
    final (_, color) = _trackStyle(track.type);
    final isMain = identical(track, _mainTrack);
    return SizedBox(
      width: width,
      height: _heightFor(track),
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: TcColors.carbon600.withValues(alpha: 0.5),
                border: const Border(
                  bottom: BorderSide(color: TcColors.carbon500),
                ),
              ),
            ),
          ),
          for (final clip in track.clips) _clipWidget(track, clip, color),
          // Slice 19: "+" at the end of the main track — the
          // CapCut-style add-clip affordance, always visible.
          if (isMain && widget.onAddClip != null)
            Positioned(
              left:
                  _x(
                    track.clips.isEmpty ? Duration.zero : track.clips.last.end,
                  ) +
                  TcSpacing.sm,
              top: 6,
              bottom: 6,
              width: 40,
              // Semantics label (slice D traversal): icon-only
              // InkWell announced nothing to a screen reader.
              child: MergeSemantics(
                child: Semantics(
                  button: true,
                  label: context.t('Add clip'),
                  child: InkWell(
                    key: const Key('add-clip-button'),
                    borderRadius: BorderRadius.circular(TcRadius.sm),
                    onTap: widget.onAddClip,
                    child: Container(
                      decoration: BoxDecoration(
                        color: TcColors.carbon500,
                        borderRadius: BorderRadius.circular(TcRadius.sm),
                        border: Border.all(color: TcColors.outline),
                      ),
                      child: const Icon(
                        Icons.add,
                        size: 24,
                        color: TcColors.matteLemon,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _clipWidget(Track track, Clip clip, Color color) {
    final selected = clip.id == _selectedClipId;
    final dimmed = track.muted || track.locked;
    return Positioned(
      left: _x(clip.start),
      top: 4,
      width: _x(clip.duration),
      height: _heightFor(track) - 8,
      child: Semantics(
        button: true,
        selected: selected,
        label: context.t('{0}, {1} to {2}{3}{4}{5}{6}{7}', [
          clip.label,
          formatTimelineTime(clip.start),
          formatTimelineTime(clip.end),
          clip.reversed ? context.t(', reversed') : '',
          clip.freezeFrame ? context.t(', freeze frame') : '',
          widget.waveformPeaksByClipId[clip.id] != null
              ? context.t(', waveform shown')
              : '',
          widget.waveformStatusByClipId[clip.id] != null
              ? context.t(', {0}', [widget.waveformStatusByClipId[clip.id]])
              : '',
          track.locked ? context.t(', track locked') : '',
        ]),
        child: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                key: Key('clip-${clip.id}'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) => _dragDown(_DragKind.move, clip, e),
                onPointerMove: _dragMove,
                onPointerUp: _dragEnd,
                onPointerCancel: _dragEnd,
                child: Container(
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: dimmed ? 0.3 : 0.65),
                    borderRadius: BorderRadius.circular(TcRadius.sm),
                    border: Border.all(
                      color: selected ? TcColors.matteLemon : color,
                      width: selected ? 2.5 : 1,
                    ),
                  ),
                  child: Stack(
                    children: [
                      if (widget.waveformPeaksByClipId[clip.id] != null &&
                          !widget.waveformPeaksByClipId[clip.id]!.isEmpty)
                        Positioned.fill(
                          child: CustomPaint(
                            key: Key('waveform-${clip.id}'),
                            painter: _WaveformPainter(
                              widget.waveformPeaksByClipId[clip.id]!,
                            ),
                          ),
                        ),
                      if (widget.waveformStatusByClipId[clip.id] != null)
                        Positioned(
                          right: 2,
                          bottom: 0,
                          child: Text(
                            widget.waveformStatusByClipId[clip.id]!,
                            key: Key('waveform-status-${clip.id}'),
                            style: TcType.caption.copyWith(
                              fontSize: 9,
                              color: TcColors.matteLemon,
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          if (clip.reversed)
                            const Icon(
                              Icons.swap_horiz,
                              size: 13,
                              color: TcColors.matteLemon,
                            ),
                          if (clip.freezeFrame)
                            const Icon(
                              Icons.ac_unit,
                              size: 13,
                              color: TcColors.matteLemon,
                            ),
                          Flexible(
                            child: Text(
                              clip.label,
                              style: TcType.caption.copyWith(
                                color: TcColors.textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (selected) ...[
              _trimHandle(
                key: Key('trim-start-${clip.id}'),
                clip: clip,
                kind: _DragKind.trimStart,
                alignment: Alignment.centerLeft,
              ),
              _trimHandle(
                key: Key('trim-end-${clip.id}'),
                clip: clip,
                kind: _DragKind.trimEnd,
                alignment: Alignment.centerRight,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _trimHandle({
    required Key key,
    required Clip clip,
    required _DragKind kind,
    required Alignment alignment,
  }) {
    return Align(
      alignment: alignment,
      child: Listener(
        key: key,
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _dragDown(kind, clip, e),
        onPointerMove: _dragMove,
        onPointerUp: _dragEnd,
        onPointerCancel: _dragEnd,
        child: Container(
          width: 14,
          decoration: BoxDecoration(
            color: TcColors.matteLemon,
            borderRadius: BorderRadius.circular(TcRadius.sm),
          ),
          child: const Icon(
            Icons.drag_handle,
            size: 12,
            color: TcColors.onMatteLemon,
          ),
        ),
      ),
    );
  }
}

/// Paints min/max peaks as Matte Lemon verticals on the clip's
/// carbon/track-colour body: one column per pixel, bucket chosen
/// by x proportion so any zoom shows the same real peaks.
class _WaveformPainter extends CustomPainter {
  const _WaveformPainter(this.peaks);

  final WaveformPeaks peaks;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.width <= 0 || size.height <= 0) return;
    final paint = Paint()
      ..color = TcColors.matteLemon.withValues(alpha: 0.85)
      ..strokeWidth = 1;
    final centre = size.height / 2;
    final half = size.height / 2 - 2;
    final columns = size.width.floor();
    for (var x = 0; x < columns; x++) {
      final bucket = (x / size.width * peaks.bucketCount).floor().clamp(
        0,
        peaks.bucketCount - 1,
      );
      final top = centre - peaks.maxs[bucket].clamp(0.0, 1.0) * half;
      var bottom = centre - peaks.mins[bucket].clamp(-1.0, 0.0) * half;
      if (bottom - top < 1) bottom = top + 1;
      canvas.drawLine(Offset(x + 0.5, top), Offset(x + 0.5, bottom), paint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      !identical(oldDelegate.peaks, peaks);
}
