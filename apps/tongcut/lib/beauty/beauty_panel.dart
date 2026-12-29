import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';

import '../design/tokens.dart';
import 'beauty_preview.dart';
import '../l10n/app_locale.dart';

/// Beauty editor panel (K3): presets, per-category strength sliders,
/// makeup/hair colour swatches, before/after (hold + split), and a
/// CPU-reference preview.
///
/// Honest scope, stated in the panel itself: no face-landmark model
/// is bundled yet, so the preview is the deterministic CPU reference
/// on a synthetic fixture face — not the user's clip — and beauty is
/// not applied in export yet. Settings are committed per clip via
/// [onCommit] (undoable in the controller) so they apply unchanged
/// once a landmark model is approved (docs/BEAUTY_MODEL_LICENCES.md).
class BeautyPanel extends StatefulWidget {
  const BeautyPanel({
    super.key,
    required this.initialSettings,
    required this.onCommit,
  });

  final BeautySettings initialSettings;

  /// Called with the full settings when a slider drag ends, a preset
  /// or colour is chosen, or reset is tapped. Dragging itself only
  /// updates the local preview, so one drag = one undo step.
  final ValueChanged<BeautySettings> onCommit;

  @override
  State<BeautyPanel> createState() => _BeautyPanelState();
}

const _categoryLabels = <BeautyCategory, String>{
  BeautyCategory.skin: 'Skin',
  BeautyCategory.faceReshape: 'Face',
  BeautyCategory.bodyReshape: 'Body',
  BeautyCategory.makeup: 'Makeup',
  BeautyCategory.hair: 'Hair',
  BeautyCategory.portraitLight: 'Light',
};

/// Colour slots shown per category (own palette below).
const _categorySlots = <BeautyCategory, List<BeautyColourSlot>>{
  BeautyCategory.makeup: [
    BeautyColourSlot.lipstick,
    BeautyColourSlot.blush,
    BeautyColourSlot.eyeshadow,
    BeautyColourSlot.eyeliner,
    BeautyColourSlot.brows,
    BeautyColourSlot.lenses,
  ],
  BeautyCategory.hair: [BeautyColourSlot.hair],
};

/// TongCut's own swatch palette (original values, no third-party
/// makeup assets).
const _palette = <String>[
  '#C96F5A',
  '#B03060',
  '#E8A08A',
  '#7A5AA0',
  '#4A3525',
  '#1A1A1A',
  '#8A6A3A',
  '#5A3A6A',
];

class _BeautyPanelState extends State<BeautyPanel> {
  final _renderer = BeautyPreviewRenderer();
  late BeautySettings _settings = widget.initialSettings;
  BeautyCategory _category = BeautyCategory.skin;
  BeforeAfterState _beforeAfter = const BeforeAfterState();
  late Uint8List _editedBytes = _renderer.renderEditedBytes(_settings);

  void _update(BeautySettings next, {bool commit = false}) {
    setState(() {
      _settings = next;
      _editedBytes = _renderer.renderEditedBytes(next);
    });
    if (commit) widget.onCommit(next);
  }

  @override
  Widget build(BuildContext context) {
    final plan = _renderer.planFor(_settings);
    final bodyActive = BeautyParameter.inCategory(BeautyCategory.bodyReshape)
        .any((p) => _settings.strengthOf(p) > 0);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(context.t('Beauty'), style: TcType.headline),
                ),
                TextButton.icon(
                  key: const Key('beauty-reset'),
                  onPressed: () =>
                      _update(BeautySettings.identity, commit: true),
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: Text(context.t('Reset')),
                ),
              ],
            ),
            Text(
              context.t(
                'Preview: CPU reference on a synthetic face. No landmark model is bundled yet, so beauty is not applied to your clip or export — settings are saved on the clip.',
              ),
              key: Key('beauty-honest-note'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.sm),
            _PreviewView(
              original: _renderer.originalBytes,
              edited: _editedBytes,
              beforeAfter: _beforeAfter,
            ),
            const SizedBox(height: TcSpacing.sm),
            Row(
              children: [
                Listener(
                  key: const Key('beauty-hold-original'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => setState(
                    () => _beforeAfter = _beforeAfter.holdOriginal(),
                  ),
                  onPointerUp: (_) =>
                      setState(() => _beforeAfter = _beforeAfter.releaseHold()),
                  onPointerCancel: (_) =>
                      setState(() => _beforeAfter = _beforeAfter.releaseHold()),
                  child: Chip(
                    avatar: Icon(Icons.visibility_outlined, size: 16),
                    label: Text(context.t('Hold: original')),
                  ),
                ),
                const SizedBox(width: TcSpacing.sm),
                ChoiceChip(
                  key: const Key('beauty-split-toggle'),
                  label: Text(context.t('Split')),
                  selected: _beforeAfter.mode == BeforeAfterMode.split,
                  onSelected: (_) =>
                      setState(() => _beforeAfter = _beforeAfter.toggleSplit()),
                ),
                if (_beforeAfter.mode == BeforeAfterMode.split)
                  Expanded(
                    child: Slider(
                      key: const Key('beauty-split-slider'),
                      value: _beforeAfter.splitPosition,
                      semanticFormatterCallback: (v) =>
                          'Split ${(v * 100).round()} percent',
                      onChanged: (v) => setState(
                        () => _beforeAfter = _beforeAfter.withSplit(v),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final preset in beautyPresets) ...[
                    ChoiceChip(
                      key: Key('beauty-preset-${preset.id}'),
                      label: Text(context.tKnown(preset.name)),
                      selected: _settings == preset.settings,
                      onSelected: (_) => _update(preset.settings, commit: true),
                    ),
                    const SizedBox(width: TcSpacing.xs),
                  ],
                ],
              ),
            ),
            const SizedBox(height: TcSpacing.sm),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final category in BeautyCategory.values) ...[
                    ChoiceChip(
                      key: Key('beauty-category-${category.name}'),
                      label: Text(context.tKnown(_categoryLabels[category]!)),
                      selected: _category == category,
                      onSelected: (_) => setState(() => _category = category),
                    ),
                    const SizedBox(width: TcSpacing.xs),
                  ],
                ],
              ),
            ),
            Flexible(
              child: ListView(
                key: const Key('beauty-controls-list'),
                shrinkWrap: true,
                children: [
                  for (final param in BeautyParameter.inCategory(_category))
                    _sliderRow(param),
                  for (final slot
                      in _categorySlots[_category] ??
                          const <BeautyColourSlot>[])
                    _swatchRow(slot),
                  if (bodyActive)
                    Padding(
                      padding: EdgeInsets.only(top: TcSpacing.sm),
                      child: Text(
                        context.t(
                          'Body reshape needs a body-landmark model; the CPU reference does not apply it yet.',
                        ),
                        key: Key('beauty-body-note'),
                        style: TcType.caption,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: TcSpacing.sm),
                    child: Text(
                      plan.passes.isEmpty
                          ? 'No beauty passes active.'
                          : 'Passes: '
                                '${plan.passes.map((p) => p.name).join(', ')}',
                      key: const Key('beauty-plan'),
                      style: TcType.caption,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sliderRow(BeautyParameter param) {
    final value = _settings.strengthOf(param);
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(context.tKnown(param.label), style: TcType.label),
        ),
        Expanded(
          child: Slider(
            key: Key('beauty-slider-${param.name}'),
            value: value.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            label: '$value',
            semanticFormatterCallback: (v) =>
                '${context.tKnown(param.label)} ${v.round()}',
            onChanged: (v) => _update(_settings.withStrength(param, v.round())),
            onChangeEnd: (v) =>
                _update(_settings.withStrength(param, v.round()), commit: true),
          ),
        ),
        SizedBox(
          width: 32,
          child: Text(
            '$value',
            key: Key('beauty-value-${param.name}'),
            style: TcType.caption,
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }

  Widget _swatchRow(BeautyColourSlot slot) {
    final selected = _settings.colourOf(slot);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: TcSpacing.xs),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              context.t('{0} colour', [
                context.tKnown(
                  slot.name[0].toUpperCase() + slot.name.substring(1),
                ),
              ]),
              style: TcType.label,
            ),
          ),
          for (final hex in _palette) ...[
            Semantics(
              button: true,
              selected: selected?.hex == hex,
              label: context.t('{0} colour {1}', [
                context.tKnown(slot.name),
                hex,
              ]),
              child: InkWell(
                key: Key('beauty-swatch-${slot.name}-$hex'),
                onTap: () => _update(
                  _settings.withColour(slot, RgbaColor.fromHex(hex)),
                  commit: true,
                ),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: Color(
                          0xFF000000 |
                              (RgbaColor.fromHex(hex).r << 16) |
                              (RgbaColor.fromHex(hex).g << 8) |
                              RgbaColor.fromHex(hex).b,
                        ),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected?.hex == hex
                              ? TcColors.matteLemon
                              : TcColors.outline,
                          width: selected?.hex == hex ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: TcSpacing.xs),
          ],
        ],
      ),
    );
  }
}

/// Before/after preview: edited full-frame; original on hold; in
/// split mode original is clipped to the left of the divider.
class _PreviewView extends StatelessWidget {
  const _PreviewView({
    required this.original,
    required this.edited,
    required this.beforeAfter,
  });

  final Uint8List original;
  final Uint8List edited;
  final BeforeAfterState beforeAfter;

  @override
  Widget build(BuildContext context) {
    Widget layer(Uint8List bytes, String key) => Image.memory(
      bytes,
      key: Key(key),
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
    );
    return Container(
      key: const Key('beauty-preview'),
      height: 220,
      color: TcColors.carbon900,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (beforeAfter.mode == BeforeAfterMode.original)
            layer(original, 'beauty-preview-original')
          else ...[
            layer(edited, 'beauty-preview-edited'),
            if (beforeAfter.mode == BeforeAfterMode.split) ...[
              ClipRect(
                child: Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: beforeAfter.splitPosition,
                  child: layer(original, 'beauty-preview-original'),
                ),
              ),
              Align(
                alignment: Alignment(beforeAfter.splitPosition * 2 - 1, 0),
                child: Container(width: 2, color: TcColors.matteLemon),
              ),
            ],
          ],
          Positioned(
            left: TcSpacing.sm,
            top: TcSpacing.sm,
            child: Text(
              beforeAfter.mode == BeforeAfterMode.edited
                  ? 'Edited (synthetic)'
                  : 'Original | Edited (synthetic)',
              key: const Key('beauty-preview-label'),
              style: TcType.caption,
            ),
          ),
        ],
      ),
    );
  }
}
