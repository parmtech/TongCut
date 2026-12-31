/// Edit sheet (N4b): keyframes, speed curves and transitions for
/// the selected clip, wiring tongcut_motion into the app.
///
/// Every control commits one undoable command through
/// [EditorController]; keyframes ride the shared preview/export
/// render graph (MotionTransformNode for transform, the
/// effect-keyframes fragment for blur/denoise/grade/effect
/// opacity — previewed as the labelled FFmpeg graph still),
/// speed curves retime video through the curve integral and
/// audio in pitch-preserved segments (0.1x-100x log sliders),
/// and transitions join base clips with FFmpeg
/// xfade/acrossfade in export while the preview stage blends the
/// same window. Only transition presets with a direct xfade
/// equivalent are offered — spin/zoom-out are not, rather than
/// exporting a substitute the preview did not show.
library;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;

import '../design/tokens.dart';
import '../home/library_packs.dart' show loadLibraryTransitions;
import 'editor_controller.dart';
import 'motion_edit.dart';
import '../l10n/app_locale.dart';

void showMotionSheet(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: MotionSheet(controller: controller),
    ),
  );
}

enum _Tab { keyframes, speed, transitions }

class _PropertySpec {
  const _PropertySpec(this.property, this.label, this.min, this.max, this.unit);
  final core.KeyframeProperty property;
  final String label;
  final double min;
  final double max;
  final String unit;
}

const _specs = <_PropertySpec>[
  _PropertySpec(core.KeyframeProperty.positionX, 'Position X', -0.5, 0.5, ''),
  _PropertySpec(core.KeyframeProperty.positionY, 'Position Y', -0.5, 0.5, ''),
  _PropertySpec(core.KeyframeProperty.scale, 'Scale', 0.1, 3, 'x'),
  _PropertySpec(core.KeyframeProperty.rotation, 'Rotation', -180, 180, '°'),
  _PropertySpec(core.KeyframeProperty.opacity, 'Opacity', 0, 1, ''),
  // Effect parameters (keyframe-depth slice): same graph,
  // easings and undo as transform keyframes.
  _PropertySpec(core.KeyframeProperty.blur, 'Blur', 0, 50, 'px'),
  _PropertySpec(core.KeyframeProperty.denoise, 'Denoise', 0, 30, ''),
  _PropertySpec(core.KeyframeProperty.brightness, 'Brightness', -100, 100, ''),
  _PropertySpec(core.KeyframeProperty.contrast, 'Contrast', -100, 100, ''),
  _PropertySpec(core.KeyframeProperty.saturation, 'Saturation', -100, 100, ''),
  _PropertySpec(
    core.KeyframeProperty.effectOpacity,
    'Effect opacity',
    0,
    1,
    '',
  ),
];

class MotionSheet extends StatefulWidget {
  const MotionSheet({super.key, required this.controller});

  final EditorController controller;

  @override
  State<MotionSheet> createState() => _MotionSheetState();
}

class _MotionSheetState extends State<MotionSheet> {
  _Tab _tab = _Tab.keyframes;
  _PropertySpec _spec = _specs[2];
  core.Easing _easing = core.Easing.easeInOut;
  double? _draftValue;
  double _constantSpeed = 1;
  List<double> _curveSpeeds = [1, 1, 0.5, 1, 1];
  double? _transitionDuration;
  List<assets.TransitionPreset> _packTransitions = const [];
  String? _packTransitionError;

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_rebuild);
    final stored = controller.selectedSpeedCurve;
    if (stored != null) {
      _constantSpeed = stored.isConstant ? stored.constantSpeed : 1;
      _curveSpeeds = [
        for (final position in [0.0, 0.25, 0.5, 0.75, 1.0])
          stored.curve.speedAt(position),
      ];
    }
    _transitionDuration = controller.selectedTransition?.durationSeconds;
    loadLibraryTransitions()
        .then((transitions) {
          if (mounted) setState(() => _packTransitions = transitions);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _packTransitionError = '$e');
        });
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller.removeListener(_rebuild);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    return SafeArea(
      child: Padding(
        key: const Key('motion-sheet'),
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    clip == null ? 'Edit' : 'Edit · ${clip.label}',
                    style: TcType.headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: context.t('Close'),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            Text(
              context.t(
                'Split, trim and reorder on the timeline below. Keyframes, speed and transitions here apply in preview and export from the same motion graph.',
              ),
              key: Key('motion-note'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.sm),
            Wrap(
              spacing: TcSpacing.xs,
              children: [
                for (final tab in _Tab.values)
                  ChoiceChip(
                    key: Key('motion-tab-${tab.name}'),
                    label: Text(switch (tab) {
                      _Tab.keyframes => 'Keyframes',
                      _Tab.speed => 'Speed',
                      _Tab.transitions => 'Transitions',
                    }),
                    selected: _tab == tab,
                    onSelected: (_) => setState(() => _tab = tab),
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
            Expanded(
              child: clip == null
                  ? Text(
                      context.t('Select a clip on the timeline first.'),
                      style: TcType.bodySecondary,
                    )
                  : SingleChildScrollView(
                      child: switch (_tab) {
                        _Tab.keyframes => _keyframes(clip),
                        _Tab.speed => _speed(clip),
                        _Tab.transitions => _transitions(clip),
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _keyframes(core.Clip clip) {
    final local = controller.selectedLocalPlayhead;
    final localSeconds = local.inMicroseconds / 1e6;
    final state = motionStateAt(clip, local, includeLayerAnimation: false);
    final currentValue = switch (_spec.property) {
      core.KeyframeProperty.positionX => state.offsetX,
      core.KeyframeProperty.positionY => state.offsetY,
      core.KeyframeProperty.scale => state.scale,
      core.KeyframeProperty.rotation => state.rotationDegrees,
      core.KeyframeProperty.opacity => state.opacity,
      core.KeyframeProperty.volume => 1.0,
      core.KeyframeProperty.blur ||
      core.KeyframeProperty.denoise ||
      core.KeyframeProperty.brightness ||
      core.KeyframeProperty.contrast ||
      core.KeyframeProperty.saturation ||
      core.KeyframeProperty.effectOpacity => effectValueAt(
        clip,
        _spec.property,
        local,
        controller.staticEffectValue(clip, _spec.property),
      ),
    };
    final value = (_draftValue ?? currentValue).clamp(_spec.min, _spec.max);
    final track = clip.keyframeTracks[_spec.property];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final spec in _specs)
              ChoiceChip(
                key: Key('motion-property-${spec.property.name}'),
                label: Text(context.tKnown(spec.label)),
                selected: _spec.property == spec.property,
                onSelected: (_) => setState(() {
                  _spec = spec;
                  _draftValue = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Container(
          key: const Key('motion-keyframe-graph'),
          height: 120,
          decoration: BoxDecoration(
            color: TcColors.carbon700,
            borderRadius: BorderRadius.circular(TcRadius.md),
            border: Border.all(color: TcColors.carbon500),
          ),
          child: CustomPaint(
            painter: _KeyframeGraphPainter(
              clip: clip,
              spec: _spec,
              playheadSeconds: localSeconds,
              staticFallback: controller.staticEffectValue(
                clip,
                _spec.property,
              ),
            ),
            size: Size.infinite,
          ),
        ),
        const SizedBox(height: TcSpacing.xs),
        Text(
          context.t('Playhead {0}s of {1}s · {2} {3}{4}', [
            localSeconds.toStringAsFixed(2),
            (clip.duration.inMicroseconds / 1e6).toStringAsFixed(2),
            _spec.label,
            currentValue.toStringAsFixed(2),
            _spec.unit,
          ]),
          key: const Key('motion-keyframe-readout'),
          style: TcType.caption,
        ),
        Row(
          children: [
            SizedBox(
              width: 104,
              child: Text(context.tKnown(_spec.label), style: TcType.label),
            ),
            Expanded(
              child: Slider(
                key: const Key('motion-keyframe-value'),
                value: value.toDouble(),
                min: _spec.min,
                max: _spec.max,
                onChanged: (v) => setState(() => _draftValue = v),
              ),
            ),
            SizedBox(
              width: 56,
              child: Text(
                '${value.toStringAsFixed(2)}${_spec.unit}',
                style: TcType.caption,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final easing in core.Easing.values)
              ChoiceChip(
                key: Key('motion-easing-${easing.name}'),
                label: Text(context.tKnown(easing.name)),
                selected: _easing == easing,
                onSelected: (_) => setState(() => _easing = easing),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton.icon(
              key: const Key('motion-add-keyframe'),
              onPressed: () {
                controller.upsertSelectedKeyframe(
                  _spec.property,
                  value.toDouble(),
                  easing: _easing,
                );
                setState(() => _draftValue = null);
              },
              icon: const Icon(Icons.diamond_outlined, size: 18),
              label: Text(context.t('Add keyframe at playhead')),
            ),
            OutlinedButton(
              key: const Key('motion-set-base'),
              onPressed: () {
                controller.setSelectedBaseValue(
                  _spec.property,
                  value.toDouble(),
                );
                setState(() => _draftValue = null);
              },
              child: Text(context.t('Set as base value')),
            ),
            TextButton(
              key: const Key('motion-clear-keyframes'),
              onPressed: clip.keyframeTracks.isEmpty
                  ? null
                  : controller.clearSelectedKeyframes,
              child: Text(context.t('Clear all keyframes')),
            ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        if (track == null || track.isEmpty)
          Text(
            context.t(
              'No keyframes on this property yet — the base value holds for the whole clip.',
            ),
            style: TcType.caption,
          )
        else
          for (final key in track.keyframes)
            ListTile(
              dense: true,
              leading: const Icon(
                Icons.diamond,
                size: 16,
                color: TcColors.matteLemon,
              ),
              title: Text(
                context.t('{0}s · {1}{2} · {3}', [
                  (key.time.inMicroseconds / 1e6).toStringAsFixed(2),
                  key.value.toStringAsFixed(2),
                  _spec.unit,
                  key.easingToNext.name,
                ]),
                style: TcType.bodySecondary,
              ),
              trailing: IconButton(
                key: Key('motion-delete-key-${key.time.inMicroseconds}'),
                icon: const Icon(Icons.delete_outline, size: 18),
                tooltip: context.t('Delete keyframe'),
                onPressed: () =>
                    controller.removeSelectedKeyframe(_spec.property, key.time),
              ),
            ),
      ],
    );
  }

  Widget _speed(core.Clip clip) {
    final stored = controller.selectedSpeedCurve;
    final span = sourceSpanForClip(clip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.t(
            'Current: {0} · timeline {1}s from {2}s of source. Following clips ripple to stay joined.',
            [
              stored == null
                  ? '${clip.speed}x constant'
                  : stored.isConstant
                  ? context.t('{0}x constant', [stored.constantSpeed])
                  : context.t('curve, average {0}x', [
                      clip.speed.toStringAsFixed(2),
                    ]),
              (clip.duration.inMicroseconds / 1e6).toStringAsFixed(2),
              (span.inMicroseconds / 1e6).toStringAsFixed(2),
            ],
          ),
          key: const Key('motion-speed-readout'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in motion.speedCurvePresets)
              ChoiceChip(
                key: Key('motion-speed-preset-${preset.id}'),
                label: Text(context.tKnown(preset.name)),
                selected: stored?.presetId == preset.id,
                onSelected: (_) => controller.setSelectedSpeedCurve(
                  preset.curve,
                  presetId: preset.id,
                ),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Row(
          children: [
            SizedBox(
              width: 104,
              child: Text(context.t('Constant'), style: TcType.label),
            ),
            Expanded(
              child: Slider(
                key: const Key('motion-speed-constant'),
                // Log scale over the full 0.1x-100x range.
                value: logSliderFromSpeed(_constantSpeed),
                min: -1,
                max: 2,
                divisions: 120,
                label: context.t('{0}x', [_constantSpeed.toStringAsFixed(2)]),
                onChanged: (v) =>
                    setState(() => _constantSpeed = speedFromLogSlider(v)),
                onChangeEnd: (v) => controller.setSelectedSpeedCurve(
                  motion.SpeedCurve.constant(speedFromLogSlider(v)),
                ),
              ),
            ),
            SizedBox(
              width: 56,
              child: Text(
                context.t('{0}x', [_constantSpeed.toStringAsFixed(2)]),
                style: TcType.caption,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t('Custom curve (speed across the clip)'),
          style: TcType.label,
        ),
        for (var i = 0; i < _curveSpeeds.length; i++)
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text('${i * 25}%', style: TcType.label),
              ),
              Expanded(
                child: Slider(
                  key: Key('motion-speed-point-$i'),
                  value: logSliderFromSpeed(_curveSpeeds[i]),
                  min: -1,
                  max: 2,
                  divisions: 120,
                  onChanged: (v) =>
                      setState(() => _curveSpeeds[i] = speedFromLogSlider(v)),
                ),
              ),
              SizedBox(
                width: 56,
                child: Text(
                  context.t('{0}x', [_curveSpeeds[i].toStringAsFixed(2)]),
                  style: TcType.caption,
                  textAlign: TextAlign.end,
                ),
              ),
            ],
          ),
        const SizedBox(height: TcSpacing.sm),
        FilledButton.icon(
          key: const Key('motion-speed-apply-curve'),
          onPressed: () => controller.setSelectedSpeedCurve(
            motion.SpeedCurve([
              for (var i = 0; i < _curveSpeeds.length; i++)
                motion.SpeedPoint.checked(
                  i / (_curveSpeeds.length - 1),
                  _curveSpeeds[i],
                ),
            ]),
          ),
          icon: const Icon(Icons.show_chart, size: 18),
          label: Text(context.t('Apply custom curve')),
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t(
            'Speed range 0.1x-100x (log sliders). Video retimes through the curve; audio follows in pitch-preserved segments at each slice\'s exact average speed, so sync is exact at slice boundaries. Reversed clips retime in playback order after chunked reverse.',
          ),
          style: TcType.caption,
        ),
      ],
    );
  }

  Widget _transitions(core.Clip clip) {
    final next = controller.nextClipAfterSelected;
    if (next == null) {
      return Text(
        context.t(
          'No clip directly after this one. Transitions join two adjacent clips on the video track — select the first of the pair.',
        ),
        key: Key('motion-transition-none'),
        style: TcType.bodySecondary,
      );
    }
    final current = controller.selectedTransition;
    final shorter =
        (clip.duration < next.duration ? clip.duration : next.duration)
            .inMicroseconds /
        1e6;
    final maxDuration = shorter < 2 ? shorter : 2.0;
    final duration = (_transitionDuration ?? current?.durationSeconds ?? 0.5)
        .clamp(0.1, maxDuration);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.t(
            '{0} to {1}{2}. Export overlaps the clips (xfade), so total duration shrinks by the transition length; preview blends the last part of this clip the same way.',
            [
              clip.label,
              next.label,
              current == null
                  ? context.t(' · hard cut')
                  : context.t(' · {0} {1}s', [
                      current.presetId ?? current.kind.name,
                      current.durationSeconds,
                    ]),
            ],
          ),
          key: const Key('motion-transition-readout'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            ChoiceChip(
              key: const Key('motion-transition-cut'),
              label: Text(context.t('Cut (none)')),
              selected: current == null,
              onSelected: (_) {
                setState(() => _transitionDuration = null);
                controller.setSelectedTransition(null);
              },
            ),
            for (final preset in offeredTransitionPresets)
              ChoiceChip(
                key: Key('motion-transition-${preset.id}'),
                label: Text(context.tKnown(preset.name)),
                selected: current?.presetId == preset.id,
                onSelected: (_) {
                  // Export-exact parameters: xfade has no softness /
                  // intensity / custom easing, so the placed
                  // instance normalises them instead of previewing
                  // a look export cannot reproduce.
                  final instance = preset
                      .instantiate(durationSeconds: duration.toDouble())
                      .copyWith(
                        softness: 0,
                        intensity: 1,
                        easing: motion.CubicBezierEasing.linear,
                      );
                  controller.setSelectedTransition(instance);
                },
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Row(
          children: [
            SizedBox(
              width: 104,
              child: Text(context.t('Duration'), style: TcType.label),
            ),
            Expanded(
              child: Slider(
                key: const Key('motion-transition-duration'),
                value: duration.toDouble(),
                min: 0.1,
                max: maxDuration,
                divisions: 38,
                label: context.t('{0}s', [duration.toStringAsFixed(2)]),
                onChanged: (v) => setState(() => _transitionDuration = v),
                onChangeEnd: (v) {
                  if (current != null) {
                    controller.setSelectedTransition(
                      current.copyWith(durationSeconds: v),
                    );
                  }
                },
              ),
            ),
            SizedBox(
              width: 56,
              child: Text(
                context.t('{0}s', [duration.toStringAsFixed(2)]),
                style: TcType.caption,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Own asset pack transitions'), style: TcType.label),
        Text(
          context.t(
            'Generated in-house; export uses the exact FFmpeg xfade primitive named by each preset. Preview follows the measured xfade geometry for every pack shape, including the dissolve pattern; pixelize, slice, distance and blur previews are close approximations, not pixel-identical.',
          ),
          key: Key('pack-transition-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        if (_packTransitionError != null)
          Text(
            context.t('Pack transitions failed to load: {0}', [
              _packTransitionError,
            ]),
            key: const Key('pack-transition-error'),
            style: TcType.caption,
          )
        else if (_packTransitions.isEmpty)
          Text(context.t('Loading pack transitions…'), style: TcType.caption)
        else
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              for (final preset in _packTransitions)
                ChoiceChip(
                  key: Key('pack-transition-${preset.id}'),
                  label: Text(context.tKnown(preset.name)),
                  selected: current?.presetId == 'pack-${preset.id}',
                  onSelected: (_) {
                    setState(
                      () => _transitionDuration = preset.defaultDurationSeconds,
                    );
                    controller.setSelectedTransition(
                      packTransitionInstance(
                        preset,
                        durationSeconds: preset.defaultDurationSeconds
                            .clamp(0.1, maxDuration)
                            .toDouble(),
                      ),
                    );
                  },
                ),
            ],
          ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t(
            'Spin and zoom-out are not offered: FFmpeg xfade has no equivalent, and TongCut does not export a substitute the preview did not show.',
          ),
          style: TcType.caption,
        ),
      ],
    );
  }
}

/// Keyframe graph: sampled motion track curve, keyframe dots and
/// the playhead, drawn from the same evaluation preview/export use.
class _KeyframeGraphPainter extends CustomPainter {
  _KeyframeGraphPainter({
    required this.clip,
    required this.spec,
    required this.playheadSeconds,
    this.staticFallback = 0,
  });

  final core.Clip clip;
  final _PropertySpec spec;
  final double playheadSeconds;
  final double staticFallback;

  @override
  void paint(Canvas canvas, Size size) {
    final duration = clip.duration.inMicroseconds / 1e6;
    if (duration <= 0) return;
    double xFor(double seconds) => size.width * (seconds / duration);
    double yFor(double value) {
      final fraction = (value - spec.min) / (spec.max - spec.min);
      return size.height * (1 - fraction.clamp(0.0, 1.0));
    }

    final grid = Paint()
      ..color = TcColors.carbon500
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final path = Path();
    const steps = 64;
    for (var i = 0; i <= steps; i++) {
      final seconds = duration * i / steps;
      final state = motionStateAt(
        clip,
        Duration(microseconds: (seconds * 1e6).round()),
        includeLayerAnimation: false,
      );
      final value = switch (spec.property) {
        core.KeyframeProperty.positionX => state.offsetX,
        core.KeyframeProperty.positionY => state.offsetY,
        core.KeyframeProperty.scale => state.scale,
        core.KeyframeProperty.rotation => state.rotationDegrees,
        core.KeyframeProperty.opacity => state.opacity,
        core.KeyframeProperty.volume => 1.0,
        core.KeyframeProperty.blur ||
        core.KeyframeProperty.denoise ||
        core.KeyframeProperty.brightness ||
        core.KeyframeProperty.contrast ||
        core.KeyframeProperty.saturation ||
        core.KeyframeProperty.effectOpacity => effectValueAt(
          clip,
          spec.property,
          Duration(microseconds: (seconds * 1e6).round()),
          staticFallback,
        ),
      };
      final point = Offset(xFor(seconds), yFor(value));
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = TcColors.matteLemon
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
    final track = clip.keyframeTracks[spec.property];
    if (track != null) {
      final dot = Paint()..color = TcColors.matteLemon;
      for (final key in track.keyframes) {
        canvas.drawCircle(
          Offset(xFor(key.time.inMicroseconds / 1e6), yFor(key.value)),
          4,
          dot,
        );
      }
    }
    canvas.drawLine(
      Offset(xFor(playheadSeconds), 0),
      Offset(xFor(playheadSeconds), size.height),
      Paint()
        ..color = TcColors.textPrimary
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_KeyframeGraphPainter old) =>
      old.clip != clip ||
      old.spec.property != spec.property ||
      old.playheadSeconds != playheadSeconds ||
      old.staticFallback != staticFallback;
}
