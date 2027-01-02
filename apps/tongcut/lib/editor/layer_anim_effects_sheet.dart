/// Effects-sheet sections: layer animation in/out/combo for
/// the selected clip (every layer type) and the video/body/
/// photo effect libraries (own presets, stackable).
///
/// Every control commits through EditorController (one
/// undoable command per commit) into the clip properties in
/// layer_animation.dart / effect_library.dart, so preview and
/// export read the same stored state. Presets a layer cannot
/// honour are disabled with the reason, never substituted:
/// rotation on drawtext layers, visual-only presets on audio,
/// library effects on text/shape/adjustment layers.
library;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;

import '../design/tokens.dart';
import 'adjustment_layer.dart';
import 'editor_controller.dart';
import 'effect_library.dart';
import 'layer_animation.dart';
import '../l10n/app_locale.dart';

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: TcSpacing.sm),
    child: Text(context.tStrict(text), style: TcType.caption),
  );
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: TcSpacing.md, bottom: TcSpacing.xs),
    child: Text(context.tStrict(text), style: TcType.title),
  );
}

/// Slider drafting locally, committing once on release.
class _DraftSlider extends StatefulWidget {
  const _DraftSlider({
    required this.sliderKey,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onCommit,
    this.divisions,
    this.format,
  });

  final Key sliderKey;
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double)? format;
  final ValueChanged<double> onCommit;

  @override
  State<_DraftSlider> createState() => _DraftSliderState();
}

class _DraftSliderState extends State<_DraftSlider> {
  double? _draft;

  @override
  Widget build(BuildContext context) {
    final value = (_draft ?? widget.value).clamp(widget.min, widget.max);
    final shown =
        widget.format?.call(value.toDouble()) ?? value.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${widget.label} $shown', style: TcType.label),
        Slider(
          key: widget.sliderKey,
          semanticFormatterCallback: (v) =>
              '${widget.label} ${widget.format?.call(v) ?? v.toStringAsFixed(2)}',
          value: value.toDouble(),
          min: widget.min,
          max: widget.max,
          divisions: widget.divisions,
          onChanged: (v) => setState(() => _draft = v),
          onChangeEnd: (v) {
            _draft = null;
            widget.onCommit(v);
          },
        ),
      ],
    );
  }
}

String _inLabel(LayerAnimIn p) => switch (p) {
  LayerAnimIn.none => 'None',
  LayerAnimIn.fade => 'Fade',
  LayerAnimIn.slideLeft => 'Slide from left',
  LayerAnimIn.slideRight => 'Slide from right',
  LayerAnimIn.slideUp => 'Slide up',
  LayerAnimIn.slideDown => 'Slide down',
  LayerAnimIn.zoom => 'Zoom in',
  LayerAnimIn.pop => 'Pop',
  LayerAnimIn.spin => 'Spin in',
  LayerAnimIn.drop => 'Drop bounce',
  LayerAnimIn.swing => 'Swing',
  LayerAnimIn.softZoom => 'Soft zoom',
};

String _outLabel(LayerAnimOut p) => switch (p) {
  LayerAnimOut.none => 'None',
  LayerAnimOut.fade => 'Fade',
  LayerAnimOut.slideLeft => 'Slide to left',
  LayerAnimOut.slideRight => 'Slide to right',
  LayerAnimOut.slideUp => 'Slide up',
  LayerAnimOut.slideDown => 'Slide down',
  LayerAnimOut.zoom => 'Zoom out',
  LayerAnimOut.shrink => 'Shrink',
  LayerAnimOut.pop => 'Pop out',
  LayerAnimOut.spin => 'Spin out',
  LayerAnimOut.drop => 'Drop away',
  LayerAnimOut.swing => 'Swing',
};

String _comboLabel(LayerAnimCombo p) => switch (p) {
  LayerAnimCombo.none => 'None',
  LayerAnimCombo.pulse => 'Pulse',
  LayerAnimCombo.float => 'Float',
  LayerAnimCombo.sway => 'Sway',
  LayerAnimCombo.spin => 'Spin',
  LayerAnimCombo.shake => 'Shake',
  LayerAnimCombo.bounce => 'Bounce',
  LayerAnimCombo.drift => 'Drift',
  LayerAnimCombo.flicker => 'Flicker',
  LayerAnimCombo.heartbeat => 'Heartbeat',
};

/// Animation in/out/combo controls for the selected clip,
/// whatever its layer type.
class LayerAnimationSection extends StatelessWidget {
  const LayerAnimationSection({required this.controller, super.key});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    if (clip == null) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Title('Animation'),
          _Note(
            'Select any clip — video, photo, overlay, text, '
            'sticker, caption, audio or effect — to set its '
            'in / out / combo animation.',
          ),
        ],
      );
    }
    final track = controller.trackOfClip(clip.id);
    final isDrawtext =
        track?.type == core.TrackType.text ||
        track?.type == core.TrackType.caption ||
        (track?.type == core.TrackType.sticker &&
            clip.mediaId == null &&
            clip.properties['stickerShapeId'] == null &&
            clip.properties['stickerAnimId'] == null);
    final isAudio = track?.type == core.TrackType.audio;
    final set = layerAnimationForClipOrNone(clip);
    void commit(LayerAnimationSet next) =>
        controller.setSelectedLayerAnimation(next);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Title('Animation'),
        _Note(
          isAudio
              ? 'Audio layer: animation is a volume envelope '
                    '(fade / swell / pulse). Visual-only presets '
                    'are disabled.'
              : isDrawtext
              ? 'Text layer: animation composes with text '
                    'animation. Rotation presets are disabled — '
                    'drawtext cannot rotate.'
              : track?.type == core.TrackType.effect
              ? 'Effect layer: animation is the effect-strength '
                    'envelope over its range.'
              : 'In / out / combo presets for this layer; '
                    'preview and export share the same formulas.',
        ),
        Text(
          '${clip.label} · ${describeLayerAnimation(set)}',
          key: const Key('layer-anim-status'),
          style: TcType.bodySecondary,
        ),
        const _Title('In'),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in LayerAnimIn.values)
              ChoiceChip(
                key: Key('layer-anim-in-${preset.name}'),
                label: Text(context.tKnown(_inLabel(preset))),
                selected: set.animationIn == preset,
                onSelected:
                    (isDrawtext && layerAnimInRotates(preset)) ||
                        (isAudio && layerAnimInVisualOnly(preset))
                    ? null
                    : (_) => commit(set.copyWith(animationIn: preset)),
              ),
          ],
        ),
        if (set.animationIn != LayerAnimIn.none)
          _DraftSlider(
            sliderKey: const Key('layer-anim-in-duration'),
            label: context.t('In duration'),
            value: set.inDurationMs.toDouble(),
            min: 100,
            max: 3000,
            divisions: 29,
            format: (v) => '${(v / 1000).toStringAsFixed(1)}s',
            onCommit: (v) => commit(set.copyWith(inDurationMs: v.round())),
          ),
        const _Title('Out'),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in LayerAnimOut.values)
              ChoiceChip(
                key: Key('layer-anim-out-${preset.name}'),
                label: Text(context.tKnown(_outLabel(preset))),
                selected: set.animationOut == preset,
                onSelected:
                    (isDrawtext && layerAnimOutRotates(preset)) ||
                        (isAudio && layerAnimOutVisualOnly(preset))
                    ? null
                    : (_) => commit(set.copyWith(animationOut: preset)),
              ),
          ],
        ),
        if (set.animationOut != LayerAnimOut.none)
          _DraftSlider(
            sliderKey: const Key('layer-anim-out-duration'),
            label: context.t('Out duration'),
            value: set.outDurationMs.toDouble(),
            min: 100,
            max: 3000,
            divisions: 29,
            format: (v) => '${(v / 1000).toStringAsFixed(1)}s',
            onCommit: (v) => commit(set.copyWith(outDurationMs: v.round())),
          ),
        const _Title('Combo'),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in LayerAnimCombo.values)
              ChoiceChip(
                key: Key('layer-anim-combo-${preset.name}'),
                label: Text(context.tKnown(_comboLabel(preset))),
                selected: set.combo == preset,
                onSelected:
                    (isDrawtext && layerAnimComboRotates(preset)) ||
                        (isAudio && layerAnimComboVisualOnly(preset))
                    ? null
                    : (_) => commit(set.copyWith(combo: preset)),
              ),
          ],
        ),
        if (set.isActive)
          OutlinedButton(
            key: const Key('layer-anim-clear'),
            onPressed: () => commit(LayerAnimationSet.none),
            child: Text(context.t('Clear animation')),
          ),
      ],
    );
  }
}

/// Video/body/photo effect library browser + stack editor for
/// the selected clip, plus add-as-range.
class EffectLibrarySection extends StatefulWidget {
  const EffectLibrarySection({required this.controller, super.key});

  final EditorController controller;

  @override
  State<EffectLibrarySection> createState() => _EffectLibrarySectionState();
}

class _EffectLibrarySectionState extends State<EffectLibrarySection> {
  EffectCategory _category = EffectCategory.video;
  String? _pickedId;
  double _strength = 0.7;
  int _rangeSeconds = 3;

  EditorController get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final track = clip == null ? null : controller.trackOfClip(clip.id);
    final canTake =
        clip != null &&
        !isAdjustmentClip(clip) &&
        (track?.type == core.TrackType.video ||
            track?.type == core.TrackType.overlay ||
            track?.type == core.TrackType.effect ||
            (track?.type == core.TrackType.sticker && clip.mediaId != null));
    final stack = controller.selectedLibraryEffects;
    final picked = _pickedId == null ? null : libraryEffectById(_pickedId!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Title('Effect library'),
        const _Note(
          'Own video / body / photo presets, stackable on the '
          'selected clip or added as a timed range. Body '
          'effects are classic edge/glow/trail/motion looks '
          'plus cutout looks from classic on-device '
          'segmentation (no segmentation model, AI skipped): '
          'cutouts are an approximation, render in export '
          'pre-render on the base clip, and preview labels '
          'them export-applied; motion looks light up '
          'whatever moves, and backdrop blur / colour centre '
          'are centre-weighted, so keep the subject centred. '
          'Temporal effects show their first-frame state in '
          'a preview still.',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final category in EffectCategory.values)
              ChoiceChip(
                key: Key('effect-library-category-${category.name}'),
                label: Text(switch (category) {
                  EffectCategory.video => 'Video effects',
                  EffectCategory.body => 'Body effects',
                  EffectCategory.photo => 'Photo effects',
                }),
                selected: _category == category,
                onSelected: (_) => setState(() {
                  _category = category;
                  _pickedId = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in libraryEffectsIn(_category))
              ChoiceChip(
                key: Key('effect-library-${preset.id}'),
                label: Text(context.tKnown(preset.label)),
                selected: _pickedId == preset.id,
                onSelected: (_) => setState(() {
                  _pickedId = preset.id;
                  final applied = stack
                      .where((e) => e.id == preset.id)
                      .firstOrNull;
                  _strength = applied?.strength ?? 0.7;
                }),
              ),
          ],
        ),
        if (picked != null) ...[
          _Note(
            '${picked.label}: ${picked.description}'
            '${picked.temporal ? ' (temporal)' : ''}',
          ),
          _DraftSlider(
            sliderKey: const Key('effect-library-strength'),
            label: context.t('Strength'),
            value: _strength,
            min: 0.05,
            max: 1,
            divisions: 19,
            format: (v) => '${(v * 100).round()}%',
            onCommit: (v) => setState(() => _strength = v),
          ),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              FilledButton(
                key: const Key('effect-library-apply'),
                onPressed: canTake
                    ? () => controller.setSelectedLibraryEffect(
                        picked.id,
                        _strength,
                      )
                    : null,
                child: Text(context.t('Apply to selected clip')),
              ),
              OutlinedButton(
                key: const Key('effect-library-add-range'),
                onPressed: () {
                  controller.addLibraryEffectRangeClip(
                    id: picked.id,
                    strength: _strength,
                    duration: Duration(seconds: _rangeSeconds),
                  );
                  Navigator.of(context).pop();
                },
                child: Text(context.t('Add as {0}s range', [_rangeSeconds])),
              ),
            ],
          ),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              for (final seconds in const [1, 2, 3, 5])
                ChoiceChip(
                  key: Key('effect-library-range-$seconds'),
                  label: Text(context.t('{0}s', [seconds])),
                  selected: _rangeSeconds == seconds,
                  onSelected: (_) => setState(() => _rangeSeconds = seconds),
                ),
            ],
          ),
        ],
        if (!canTake)
          const _Note(
            'Select a video, overlay, photo or effect clip to '
            'apply library effects to it (text, shape-sticker, '
            'audio and adjustment layers cannot take them); '
            'adding as a range always works.',
          ),
        if (stack.isNotEmpty) ...[
          const _Title('Applied to selected clip'),
          for (final applied in stack)
            ListTile(
              dense: true,
              title: Text(context.tKnown(applied.preset.label)),
              subtitle: Text(
                '${applied.preset.category.name} · '
                '${(applied.strength * 100).round()}%',
                style: TcType.caption,
              ),
              trailing: IconButton(
                key: Key('effect-library-remove-${applied.id}'),
                icon: const Icon(Icons.close),
                tooltip: context.t('Remove {0}', [applied.preset.label]),
                onPressed: () =>
                    controller.removeSelectedLibraryEffect(applied.id),
              ),
            ),
          OutlinedButton(
            key: const Key('effect-library-clear'),
            onPressed: () => controller.removeSelectedLibraryEffect(),
            child: Text(context.t('Clear all library effects')),
          ),
        ],
      ],
    );
  }
}

/// Effect plugin section (slice 11): registered plugins and
/// their declarative effects, typed parameter sliders, apply
/// to selected clip / add as range, and honest missing-plugin
/// labels for effects recorded by other builds. Plugins are
/// declarative descriptors compiled by TongCut — no plugin
/// code ever runs (see docs/EFFECT_PLUGIN_API.md).
class PluginEffectSection extends StatefulWidget {
  const PluginEffectSection({required this.controller, super.key});

  final EditorController controller;

  @override
  State<PluginEffectSection> createState() => _PluginEffectSectionState();
}

class _PluginEffectSectionState extends State<PluginEffectSection> {
  String? _pickedKey; // pluginId/effectId
  final Map<String, double> _values = {};

  EditorController get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final track = clip == null ? null : controller.trackOfClip(clip.id);
    final canTake =
        clip != null &&
        !isAdjustmentClip(clip) &&
        (track?.type == core.TrackType.video ||
            track?.type == core.TrackType.overlay ||
            track?.type == core.TrackType.effect ||
            (track?.type == core.TrackType.sticker && clip.mediaId != null));
    final resolutions = controller.selectedPluginResolutions;
    core.EffectPluginDescriptor? pickedPlugin;
    core.PluginEffectDescriptor? pickedEffect;
    for (final plugin in controller.effectPlugins) {
      for (final effect in plugin.effects) {
        if ('${plugin.id}/${effect.id}' == _pickedKey) {
          pickedPlugin = plugin;
          pickedEffect = effect;
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Title('Effect plugins'),
        const _Note(
          'Declarative effect plugins compiled by TongCut '
          '(preview = export). Plugin descriptors carry typed '
          'parameters and an allowlisted graph template only — '
          'no plugin code runs, ever. A project using a plugin '
          'this build does not have labels it missing and '
          'export refuses until it is removed or installed.',
        ),
        for (final plugin in controller.effectPlugins) ...[
          _Note(
            '${plugin.displayName} v${plugin.version} '
            '(${plugin.id}, API ${plugin.apiVersion})',
          ),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              for (final effect in plugin.effects)
                ChoiceChip(
                  key: Key('plugin-effect-${effect.id}'),
                  label: Text(context.tKnown(effect.label)),
                  selected: _pickedKey == '${plugin.id}/${effect.id}',
                  onSelected: (_) => setState(() {
                    _pickedKey = '${plugin.id}/${effect.id}';
                    _values
                      ..clear()
                      ..addEntries([
                        for (final param in effect.params)
                          if (param.defaultValue is num)
                            MapEntry(
                              param.id,
                              (param.defaultValue as num).toDouble(),
                            ),
                      ]);
                  }),
                ),
            ],
          ),
        ],
        if (pickedPlugin != null && pickedEffect != null) ...[
          _Note(pickedEffect.description),
          for (final param in pickedEffect.params)
            if (param.type == core.PluginParamType.number ||
                param.type == core.PluginParamType.integer)
              _DraftSlider(
                sliderKey: Key('plugin-param-${param.id}'),
                label: param.label,
                value:
                    _values[param.id] ?? (param.defaultValue as num).toDouble(),
                min: param.min!,
                max: param.max!,
                divisions: 20,
                format: (v) => v.toStringAsFixed(2),
                onCommit: (v) => setState(() => _values[param.id] = v),
              ),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              FilledButton(
                key: const Key('plugin-effect-apply'),
                onPressed: canTake
                    ? () => controller.setSelectedPluginEffect(
                        pickedPlugin!.id,
                        pickedEffect!.id,
                        {..._values},
                      )
                    : null,
                child: Text(context.t('Apply to selected clip')),
              ),
              OutlinedButton(
                key: const Key('plugin-effect-add-range'),
                onPressed: () {
                  controller.addPluginEffectRangeClip(
                    pluginId: pickedPlugin!.id,
                    effectId: pickedEffect!.id,
                    params: {..._values},
                  );
                  Navigator.of(context).pop();
                },
                child: Text(context.t('Add as 3s range')),
              ),
            ],
          ),
        ],
        if (!canTake)
          const _Note(
            'Select a video, overlay, photo or effect clip to '
            'apply plugin effects to it; adding as a range '
            'always works.',
          ),
        if (resolutions.isNotEmpty) ...[
          const _Title('Plugin effects on selected clip'),
          for (final resolution in resolutions)
            ListTile(
              dense: true,
              title: Text(
                resolution.isOk ? resolution.effect!.label : resolution.detail,
                key: Key('plugin-resolution-${resolution.applied.pluginId}'),
              ),
              subtitle: Text(
                resolution.isOk
                    ? resolution.detail
                    : 'Not applied — export will refuse until '
                          'removed or the plugin is installed.',
                style: TcType.caption,
              ),
              trailing: IconButton(
                key: Key('plugin-effect-remove-${resolution.applied.effectId}'),
                icon: const Icon(Icons.close),
                tooltip: context.t('Remove plugin effect'),
                onPressed: () => controller.removeSelectedPluginEffect(
                  resolution.applied.pluginId,
                  resolution.applied.effectId,
                ),
              ),
            ),
        ],
      ],
    );
  }
}
