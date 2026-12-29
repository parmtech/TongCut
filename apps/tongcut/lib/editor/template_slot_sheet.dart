import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;

import '../design/tokens.dart';
import '../home/template_catalog.dart'
    show loadStarterFilters, loadStarterTransitions;
import 'colour_grade.dart' show gradeForPackFilter;
import 'editor_controller.dart';
import 'motion_edit.dart' show packTransitionInstance;
import 'template_slots.dart';
import '../l10n/app_locale.dart';

/// Template media-slot sheet (slice 7): fill each slot with the
/// user's own media (bin, file path, or system picker), replace
/// it, trim which part of the source fills the slot and how long
/// the slot runs (rippling later clips), or clear it back to a
/// placeholder. Every action is one undoable command through
/// [EditorController]; refusals surface in the editor status.
///
/// On first fill the template's recorded pack filter grade and
/// slot transition-in (own asset pack) apply for real — preview
/// and export share the render graph / xfade, so what the slot
/// shows is what exports. Empty slots refuse export by name.
void showTemplateSlotSheet(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: _TemplateSlotSheet(controller: controller),
    ),
  );
}

class _TemplateSlotSheet extends StatefulWidget {
  const _TemplateSlotSheet({required this.controller});
  final EditorController controller;

  @override
  State<_TemplateSlotSheet> createState() => _TemplateSlotSheetState();
}

class _TemplateSlotSheetState extends State<_TemplateSlotSheet> {
  List<assets.FilterPreset> _filters = const [];
  List<assets.TransitionPreset> _transitions = const [];
  String? _packError;

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_rebuild);
    Future.wait([loadStarterFilters(), loadStarterTransitions()])
        .then((loaded) {
          if (!mounted) return;
          setState(() {
            _filters = loaded[0] as List<assets.FilterPreset>;
            _transitions = loaded[1] as List<assets.TransitionPreset>;
          });
        })
        .catchError((Object e) {
          if (mounted) setState(() => _packError = '$e');
        });
  }

  @override
  void dispose() {
    controller.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  assets.FilterPreset? _filterFor(core.Clip clip) {
    final id = clip.properties['filterId'];
    if (id is! String) return null;
    for (final f in _filters) {
      if (f.id == id) return f;
    }
    return null;
  }

  motion.TransitionInstance? _transitionFor(String? id) {
    if (id == null) return null;
    for (final t in _transitions) {
      if (t.id == id) return packTransitionInstance(t);
    }
    return null;
  }

  void _fillFromBin(core.Clip clip, String mediaId) {
    final slots = controller.templateSlots;
    final i = slots.indexWhere((c) => c.id == clip.id);
    final next = i >= 0 && i + 1 < slots.length ? slots[i + 1] : null;
    final preset = _filterFor(clip);
    controller.fillTemplateSlot(
      clip.id,
      mediaId,
      templateGrade: preset == null ? null : gradeForPackFilter(preset),
      packFilterId: preset?.id,
      transitionIn: _transitionFor(clip.properties['transitionIn'] as String?),
      transitionOut: next == null
          ? null
          : _transitionFor(next.properties['transitionIn'] as String?),
    );
  }

  Future<void> _fillFromPath(core.Clip clip) async {
    final field = TextEditingController();
    final path = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Fill {0}', [templateSlotName(clip)])),
        content: TextField(
          key: const Key('template-slot-path-field'),
          controller: field,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.t('Video or image file path'),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            key: const Key('template-slot-path-confirm'),
            onPressed: () => Navigator.of(context).pop(field.text),
            child: Text(context.t('Fill slot')),
          ),
        ],
      ),
    );
    if (path == null || path.trim().isEmpty || !mounted) return;
    final slots = controller.templateSlots;
    final i = slots.indexWhere((c) => c.id == clip.id);
    final next = i >= 0 && i + 1 < slots.length ? slots[i + 1] : null;
    final preset = _filterFor(clip);
    await controller.importIntoTemplateSlot(
      clip.id,
      path,
      templateGrade: preset == null ? null : gradeForPackFilter(preset),
      packFilterId: preset?.id,
      transitionIn: _transitionFor(clip.properties['transitionIn'] as String?),
      transitionOut: next == null
          ? null
          : _transitionFor(next.properties['transitionIn'] as String?),
    );
  }

  String _secs(Duration d) => '${(d.inMicroseconds / 1e6).toStringAsFixed(1)}s';

  @override
  Widget build(BuildContext context) {
    final slots = controller.templateSlots;
    return Material(
      color: TcColors.carbon800,
      child: ListView(
        key: const Key('template-slot-sheet'),
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          Text(context.t('Template media slots'), style: TcType.title),
          const SizedBox(height: TcSpacing.xs),
          Text(
            slots.isEmpty
                ? 'This project has no template slots. Open a '
                      'template from Home to fill its slots with '
                      'your own media.'
                : '${controller.filledTemplateSlotCount} of '
                      '${slots.length} slots filled. Fill each slot '
                      'with your own video or photo; replace and '
                      'trim per slot any time (undoable). Export '
                      'refuses while a slot is empty.',
            key: const Key('template-slot-summary'),
            style: TcType.caption,
          ),
          if (_packError != null)
            Text(
              context.t(
                'Own pack presets failed to load: {0} (slots still fill; template filter/transition will not auto-apply).',
                [_packError],
              ),
              style: TcType.caption,
            ),
          const SizedBox(height: TcSpacing.md),
          for (final clip in slots) _slotCard(clip),
          const SizedBox(height: TcSpacing.sm),
          Text(context.tStrict(controller.status), style: TcType.caption),
        ],
      ),
    );
  }

  Widget _slotCard(core.Clip clip) {
    final filled = clip.mediaId != null;
    final asset = filled ? controller.binById[clip.mediaId] : null;
    final assetSeconds = asset?.duration == null
        ? null
        : asset!.duration!.inMicroseconds / 1e6;
    final maxSourceIn = assetSeconds == null
        ? 0.0
        : (assetSeconds - clip.duration.inMicroseconds / 1e6)
              .clamp(0.0, double.infinity)
              .toDouble();
    return Card(
      key: Key('template-slot-${clip.id}'),
      margin: const EdgeInsets.only(bottom: TcSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  filled
                      ? Icons.movie_outlined
                      : Icons.add_photo_alternate_outlined,
                  color: filled ? TcColors.matteLemon : TcColors.textSecondary,
                ),
                const SizedBox(width: TcSpacing.sm),
                Expanded(
                  child: Text(
                    '${templateSlotName(clip)} · '
                    '${_secs(clip.duration)} · '
                    '${filled ? clip.label : 'empty — add media'}',
                    style: TcType.label,
                  ),
                ),
                if (filled)
                  Text(
                    context.t('source {0}–{1}', [
                      _secs(clip.sourceIn),
                      _secs(clip.sourceOut),
                    ]),
                    style: TcType.caption,
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
            Wrap(
              spacing: TcSpacing.xs,
              runSpacing: TcSpacing.xs,
              children: [
                OutlinedButton.icon(
                  key: Key('template-slot-path-${clip.id}'),
                  onPressed: controller.busy ? null : () => _fillFromPath(clip),
                  icon: const Icon(Icons.file_open_outlined, size: 16),
                  label: Text(
                    filled
                        ? context.t('Replace from file')
                        : context.t('Fill from file'),
                  ),
                ),
                if (controller.canPickMedia)
                  OutlinedButton.icon(
                    key: Key('template-slot-pick-${clip.id}'),
                    onPressed: controller.busy
                        ? null
                        : () {
                            final slots = controller.templateSlots;
                            final i = slots.indexWhere((c) => c.id == clip.id);
                            final next = i >= 0 && i + 1 < slots.length
                                ? slots[i + 1]
                                : null;
                            final preset = _filterFor(clip);
                            controller.importIntoTemplateSlotFromPicker(
                              clip.id,
                              gallery: true,
                              templateGrade: preset == null
                                  ? null
                                  : gradeForPackFilter(preset),
                              packFilterId: preset?.id,
                              transitionIn: _transitionFor(
                                clip.properties['transitionIn'] as String?,
                              ),
                              transitionOut: next == null
                                  ? null
                                  : _transitionFor(
                                      next.properties['transitionIn']
                                          as String?,
                                    ),
                            );
                          },
                    icon: const Icon(Icons.photo_library_outlined, size: 16),
                    label: Text(context.t('Pick media')),
                  ),
                OutlinedButton.icon(
                  key: Key('template-slot-preview-${clip.id}'),
                  onPressed: () {
                    controller.selectClip(clip.id);
                    controller.setPlayhead(clip.start);
                  },
                  icon: const Icon(Icons.play_arrow_outlined, size: 16),
                  label: Text(context.t('Preview slot')),
                ),
                if (filled)
                  OutlinedButton.icon(
                    key: Key('template-slot-clear-${clip.id}'),
                    onPressed: () => controller.clearTemplateSlot(clip.id),
                    icon: const Icon(Icons.clear, size: 16),
                    label: Text(context.t('Clear')),
                  ),
              ],
            ),
            if (controller.mediaBin.isNotEmpty) ...[
              const SizedBox(height: TcSpacing.sm),
              Text(context.t('From media bin'), style: TcType.caption),
              Wrap(
                spacing: TcSpacing.xs,
                runSpacing: TcSpacing.xs,
                children: [
                  for (final binAsset in controller.mediaBin)
                    ActionChip(
                      key: Key('template-slot-bin-${clip.id}-${binAsset.id}'),
                      avatar: Icon(
                        binAsset.kind.name == 'audio'
                            ? Icons.audiotrack_outlined
                            : binAsset.kind.name == 'image'
                            ? Icons.image_outlined
                            : Icons.movie_outlined,
                        size: 16,
                      ),
                      label: Text(
                        clip.mediaId == binAsset.id
                            ? '${binAsset.displayName} (current)'
                            : binAsset.displayName,
                      ),
                      onPressed: clip.mediaId == binAsset.id
                          ? null
                          : () => _fillFromBin(clip, binAsset.id),
                    ),
                ],
              ),
            ],
            if (filled && maxSourceIn > 0) ...[
              const SizedBox(height: TcSpacing.sm),
              Row(
                children: [
                  SizedBox(
                    width: 110,
                    child: Text(
                      context.t('Source start'),
                      style: TcType.caption,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      key: Key('template-slot-sourcein-${clip.id}'),
                      value: (clip.sourceIn.inMicroseconds / 1e6).clamp(
                        0.0,
                        maxSourceIn,
                      ),
                      min: 0,
                      max: maxSourceIn,
                      label: _secs(clip.sourceIn),
                      onChanged: (_) {},
                      onChangeEnd: (v) => controller.trimTemplateSlot(
                        clip.id,
                        sourceIn: Duration(microseconds: (v * 1e6).round()),
                      ),
                    ),
                  ),
                  Text(_secs(clip.sourceIn), style: TcType.caption),
                ],
              ),
            ],
            Row(
              children: [
                SizedBox(
                  width: 110,
                  child: Text(context.t('Slot length'), style: TcType.caption),
                ),
                Expanded(
                  child: Slider(
                    key: Key('template-slot-length-${clip.id}'),
                    value: (clip.duration.inMicroseconds / 1e6).clamp(
                      0.2,
                      15.0,
                    ),
                    min: 0.2,
                    max: 15,
                    divisions: 148,
                    label: _secs(clip.duration),
                    onChanged: (_) {},
                    onChangeEnd: (v) => controller.trimTemplateSlot(
                      clip.id,
                      duration: Duration(microseconds: (v * 1e6).round()),
                    ),
                  ),
                ),
                Text(_secs(clip.duration), style: TcType.caption),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
