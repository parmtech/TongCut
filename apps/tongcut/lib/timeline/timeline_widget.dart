import 'package:material_ui/material_ui.dart';
import 'package:tongcut_core/tongcut_core.dart';

import '../design/tokens.dart';
import 'demo_timeline.dart';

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

  @override
  State<TimelineWidget> createState() => _TimelineWidgetState();
}

class _TimelineWidgetState extends State<TimelineWidget> {
  static const _headerWidth = 148.0;
  static const _rulerHeight = 24.0;
  static const _trackHeight = 44.0;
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

  // Drag state. Every move is applied to the snapshot taken at pointer
  // down, so a drag is deterministic and never accumulates error.
  _DragKind? _dragKind;
  Timeline? _dragBase;
  Clip? _dragClip;
  double _dragStartX = 0;
  bool _scrubbing = false;

  @override
  void initState() {
    super.initState();
    _timeline = widget.initialTimeline ?? demoTimeline();
    _status = widget.initialTimeline == null
        ? 'Demo data — no media imported yet'
        : 'Timeline ready — split, trim, drag to reorder';
    _playhead = widget.initialPlayhead;
    _selectedClipId = widget.initialSelectedClipId;
    _pxPerSecond = widget.initialPxPerSecond.clamp(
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

  void _dragDown(_DragKind kind, Clip clip, PointerDownEvent event) {
    _select(clip.id);
    setState(() {
      _dragKind = kind;
      _dragBase = _timeline;
      _dragClip = clip;
      _dragStartX = event.position.dx;
      _snapTime = null;
    });
  }

  void _dragMove(PointerMoveEvent event) {
    final kind = _dragKind;
    final base = _dragBase;
    final clip = _dragClip;
    if (kind == null || base == null || clip == null) return;
    final delta = _durationForPx(event.position.dx - _dragStartX);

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
          final next = base.trimClipStart(clip.id, newStart - clip.start);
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
          final next = base.trimClipEnd(clip.id, newEnd - clip.end);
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

  void _dragEnd() {
    setState(() {
      _dragKind = null;
      _dragBase = null;
      _dragClip = null;
      _snapTime = null;
    });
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
    final contentWidth = _x(_timeline.duration) + _pxPerSecond * 2;
    final tracksHeight = _timeline.tracks.length * _trackHeight;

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
                const Text('Timeline', style: TcType.title),
                const SizedBox(width: TcSpacing.sm),
                if (widget.initialTimeline == null)
                  const Flexible(
                    child: Chip(
                      label: Text('demo data', overflow: TextOverflow.ellipsis),
                    ),
                  ),
                const Spacer(),
                Text(
                  formatTimelineTime(_playhead),
                  key: const Key('playhead-time'),
                  style: TcType.label,
                ),
                const SizedBox(width: TcSpacing.sm),
                FilledButton.tonalIcon(
                  key: const Key('split-button'),
                  onPressed: _splitAtPlayhead,
                  icon: const Icon(Icons.content_cut, size: 16),
                  label: const Text('Split'),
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
                    label: '${_pxPerSecond.round()} px/s',
                    onChanged: (v) => setState(() => _pxPerSecond = v),
                  ),
                ),
                const Icon(
                  Icons.zoom_in,
                  size: 18,
                  color: TcColors.textSecondary,
                ),
                const SizedBox(width: TcSpacing.sm),
                Text(
                  '${_pxPerSecond.round()} px/s',
                  key: const Key('zoom-label'),
                  style: TcType.caption,
                ),
              ],
            ),
          ),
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
                    child: Stack(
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
                      ],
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
              _status,
              key: const Key('timeline-status'),
              style: TcType.caption,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _trackHeader(Track track) {
    final (icon, _) = _trackStyle(track.type);
    return SizedBox(
      height: _trackHeight,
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
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            tooltip: track.muted
                ? 'Unmute ${track.name}'
                : 'Mute ${track.name}',
            icon: Icon(
              track.muted ? Icons.volume_off : Icons.volume_up_outlined,
              color: track.muted ? TcColors.matteLemon : TcColors.textSecondary,
            ),
            onPressed: () => _toggleMute(track),
          ),
          IconButton(
            key: Key('lock-${track.id}'),
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            tooltip: track.locked
                ? 'Unlock ${track.name}'
                : 'Lock ${track.name}',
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
      onPointerDown: (event) {
        setState(() => _scrubbing = true);
        _scrubTo(event.localPosition.dx);
      },
      onPointerMove: (event) => _scrubTo(event.localPosition.dx),
      onPointerUp: (_) => setState(() => _scrubbing = false),
      onPointerCancel: (_) => setState(() => _scrubbing = false),
      child: SizedBox(
        width: width,
        height: _rulerHeight,
        child: Stack(
          children: [
            for (var s = 0; s <= totalSeconds; s++)
              Positioned(
                left: s * _pxPerSecond,
                top: 4,
                child: Text('${s}s', style: TcType.caption),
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
    return SizedBox(
      width: width,
      height: _trackHeight,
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
      height: _trackHeight - 8,
      child: Semantics(
        button: true,
        selected: selected,
        label:
            '${clip.label}, ${formatTimelineTime(clip.start)} to '
            '${formatTimelineTime(clip.end)}${track.locked ? ', track locked' : ''}',
        child: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                key: Key('clip-${clip.id}'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) => _dragDown(_DragKind.move, clip, e),
                onPointerMove: _dragMove,
                onPointerUp: (_) => _dragEnd(),
                onPointerCancel: (_) => _dragEnd(),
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
                  child: Text(
                    clip.label,
                    style: TcType.caption.copyWith(color: TcColors.textPrimary),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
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
        onPointerUp: (_) => _dragEnd(),
        onPointerCancel: (_) => _dragEnd(),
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
