import 'package:material_ui/material_ui.dart';

import '../design/tokens.dart';
import '../timeline/timeline_widget.dart' show formatTimelineTime;
import 'editor_controller.dart';
import '../l10n/app_locale.dart';

/// Clip sheet (timeline-completeness slice): duplicate, ripple
/// delete, reverse, freeze-frame, replace media (keeping timing
/// and effects) and timeline markers (add/name/jump/delete) for
/// the selected clip. Every action is one undoable command through
/// [EditorController]; refusals (missing media, wrong kind, too
/// short, image reverse/freeze) surface in
/// the editor status, never a silent clamp.
///
/// Preview honesty: reverse/freeze preview is the labelled
/// FFmpeg-still path mapped to the exact source instant (the
/// decoder texture cannot play backwards or hold a frame); export
/// uses chunked FFmpeg reverse (bounded memory, variable speed
/// curves retime in playback order) and a looped held frame with
/// silent audio. Markers follow ripple edits.
void showClipSheet(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.88,
      child: _ClipSheet(controller: controller),
    ),
  );
}

class _ClipSheet extends StatefulWidget {
  const _ClipSheet({required this.controller});
  final EditorController controller;

  @override
  State<_ClipSheet> createState() => _ClipSheetState();
}

class _ClipSheetState extends State<_ClipSheet> {
  final _markerField = TextEditingController();

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_rebuild);
  }

  @override
  void dispose() {
    controller.removeListener(_rebuild);
    _markerField.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<void> _renameMarker(String markerId, String current) async {
    final field = TextEditingController(text: current);
    final label = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Rename marker'), style: TcType.title),
        content: TextField(
          key: const Key('clip-sheet-marker-name'),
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
            key: const Key('clip-sheet-marker-save'),
            onPressed: () => Navigator.of(context).pop(field.text.trim()),
            child: Text(context.t('Save')),
          ),
        ],
      ),
    );
    if (label != null && label.isNotEmpty) {
      controller.renameMarker(markerId, label);
    }
  }

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final markers = controller.timeline.markers;
    return Material(
      color: TcColors.carbon800,
      child: ListView(
        key: const Key('clip-sheet'),
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          Text(context.t('Clip'), style: TcType.title),
          const SizedBox(height: TcSpacing.xs),
          Text(
            clip == null
                ? 'Select a clip on the timeline first. Markers '
                      'below work without a selection.'
                : '"${clip.label}" '
                      '${formatTimelineTime(clip.start)}–'
                      '${formatTimelineTime(clip.end)}'
                      '${clip.reversed ? ' · reversed' : ''}'
                      '${clip.freezeFrame ? ' · freeze frame' : ''}',
            key: const Key('clip-sheet-selected'),
            style: TcType.caption,
          ),
          const SizedBox(height: TcSpacing.md),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-duplicate'),
                onPressed: clip == null
                    ? null
                    : controller.duplicateSelectedClip,
                icon: const Icon(Icons.content_copy, size: 16),
                label: Text(context.t('Duplicate')),
              ),
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-ripple-delete'),
                onPressed: clip == null
                    ? null
                    : () => controller.deleteClip(clip.id, ripple: true),
                icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                label: Text(context.t('Ripple delete')),
              ),
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-delete'),
                onPressed: clip == null
                    ? null
                    : () => controller.deleteClip(clip.id),
                icon: const Icon(Icons.delete_outline, size: 16),
                label: Text(context.t('Delete (keep gap)')),
              ),
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-reverse'),
                onPressed: clip == null
                    ? null
                    : controller.toggleSelectedReverse,
                icon: const Icon(Icons.swap_horiz, size: 16),
                label: Text(
                  (clip?.reversed ?? false) ? 'Un-reverse' : 'Reverse',
                ),
              ),
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-freeze'),
                onPressed: clip == null
                    ? null
                    : controller.toggleSelectedFreeze,
                icon: const Icon(Icons.ac_unit, size: 16),
                label: Text(
                  (clip?.freezeFrame ?? false)
                      ? 'Unfreeze'
                      : 'Freeze at playhead',
                ),
              ),
            ],
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(
            context.t(
              'Duplicate inserts after the clip and shifts following clips right; ripple delete closes the gap; markers follow both. Reverse exports in bounded chunks; freeze holds the playhead frame with silent audio. Preview of both is the labelled still frame at the exact source instant.',
            ),
            style: TcType.caption,
          ),
          const SizedBox(height: TcSpacing.lg),
          Text(context.t('Replace media'), style: TcType.title),
          const SizedBox(height: TcSpacing.xs),
          Text(
            context.t(
              'Keeps timing, speed, keyframes and effects. Media that is the wrong kind or too short for the clip is refused with the reason, never clamped.',
            ),
            style: TcType.caption,
          ),
          const SizedBox(height: TcSpacing.sm),
          if (controller.mediaBin.isEmpty)
            Text(
              context.t(
                'Media bin is empty — import media first, then replace from here.',
              ),
              style: TcType.caption,
            ),
          for (final asset in controller.mediaBin)
            ListTile(
              key: Key('replace-media-${asset.id}'),
              dense: true,
              leading: Icon(
                asset.kind.name == 'audio'
                    ? Icons.audiotrack_outlined
                    : asset.kind.name == 'image'
                    ? Icons.image_outlined
                    : Icons.movie_outlined,
                color: TcColors.textSecondary,
              ),
              title: Text(
                context.tKnown(asset.displayName),
                style: TcType.label,
              ),
              subtitle: Text(
                asset.duration == null
                    ? asset.kind.name
                    : '${asset.kind.name} · '
                          '${(asset.duration!.inMicroseconds / 1e6).toStringAsFixed(1)}s',
                style: TcType.caption,
              ),
              trailing: FilledButton.tonal(
                key: Key('replace-media-button-${asset.id}'),
                onPressed: clip == null || clip.mediaId == asset.id
                    ? null
                    : () => controller.replaceSelectedClipMedia(asset.id),
                child: Text(
                  clip?.mediaId == asset.id
                      ? context.t('Current')
                      : context.t('Replace'),
                ),
              ),
            ),
          const SizedBox(height: TcSpacing.lg),
          Text(context.t('Markers'), style: TcType.title),
          const SizedBox(height: TcSpacing.sm),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('clip-sheet-marker-field'),
                  controller: _markerField,
                  decoration: InputDecoration(
                    labelText: context.t('Marker name (at playhead)'),
                  ),
                ),
              ),
              const SizedBox(width: TcSpacing.sm),
              FilledButton.tonalIcon(
                key: const Key('clip-sheet-add-marker'),
                onPressed: () {
                  controller.addMarkerAtPlayhead(label: _markerField.text);
                  _markerField.clear();
                },
                icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                label: Text(context.t('Add')),
              ),
            ],
          ),
          const SizedBox(height: TcSpacing.sm),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              OutlinedButton.icon(
                key: const Key('clip-sheet-prev-marker'),
                onPressed: controller.jumpToPreviousMarker,
                icon: const Icon(Icons.skip_previous, size: 16),
                label: Text(context.t('Previous')),
              ),
              OutlinedButton.icon(
                key: const Key('clip-sheet-next-marker'),
                onPressed: controller.jumpToNextMarker,
                icon: const Icon(Icons.skip_next, size: 16),
                label: Text(context.t('Next')),
              ),
            ],
          ),
          if (markers.isEmpty)
            Padding(
              padding: EdgeInsets.only(top: TcSpacing.sm),
              child: Text(context.t('No markers yet.'), style: TcType.caption),
            ),
          for (final marker in markers)
            ListTile(
              key: Key('clip-sheet-marker-${marker.id}'),
              dense: true,
              leading: Icon(Icons.bookmark, color: Color(marker.colorArgb)),
              title: Text(context.tKnown(marker.label), style: TcType.label),
              subtitle: Text(
                formatTimelineTime(marker.time),
                style: TcType.caption,
              ),
              onTap: () => controller.jumpToMarker(marker.id),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: Key('clip-sheet-marker-rename-${marker.id}'),
                    tooltip: context.t('Rename marker'),
                    icon: const Icon(Icons.edit, size: 18),
                    onPressed: () => _renameMarker(marker.id, marker.label),
                  ),
                  IconButton(
                    key: Key('clip-sheet-marker-delete-${marker.id}'),
                    tooltip: context.t('Delete marker'),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: () => controller.deleteMarker(marker.id),
                  ),
                ],
              ),
            ),
          const SizedBox(height: TcSpacing.md),
          Text(
            context.tStrict(controller.status),
            key: const Key('clip-sheet-status'),
            style: TcType.caption,
          ),
        ],
      ),
    );
  }
}
