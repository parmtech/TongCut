import 'package:material_ui/material_ui.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;

import '../design/tokens.dart';
import 'editor_controller.dart';
import '../l10n/app_locale.dart';

/// Canvas depth sheet (burn-down slice 1): ratio incl. original /
/// custom, crop, rotate (quarter + fine), flip, zoom/pan,
/// background (colour / blurred fill / image) and frame border.
///
/// Every control commits one undoable command through
/// [EditorController.updateCanvas]; the state rides the shared
/// render graph, so preview and export compile the identical
/// canvas stage. Blur/image backgrounds preview live in the
/// GPU shader (cover fill + Gaussian / cover image, dimmed);
/// a missing background image routes to the labelled graph
/// still instead of showing a wrong background.
void showCanvasSheet(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: CanvasSheet(controller: controller),
    ),
  );
}

const _swatches = <String, int>{
  'black': 0xFF000000,
  'white': 0xFFFFFFFF,
  'lemon': 0xFFE8E277,
  'carbon': 0xFF1A1A20,
  'red': 0xFFE53935,
  'blue': 0xFF1E88E5,
  'green': 0xFF43A047,
  'pink': 0xFFD81B60,
};

class CanvasSheet extends StatefulWidget {
  const CanvasSheet({super.key, required this.controller});
  final EditorController controller;

  @override
  State<CanvasSheet> createState() => _CanvasSheetState();
}

class _CanvasSheetState extends State<CanvasSheet> {
  late final TextEditingController _widthField;
  late final TextEditingController _heightField;
  late final TextEditingController _imageField;

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    final canvas = controller.project.canvas;
    _widthField = TextEditingController(text: '${canvas.width}');
    _heightField = TextEditingController(text: '${canvas.height}');
    _imageField = TextEditingController(text: canvas.backgroundImagePath ?? '');
  }

  @override
  void dispose() {
    _widthField.dispose();
    _heightField.dispose();
    _imageField.dispose();
    super.dispose();
  }

  void _update(
    String label,
    core.CanvasSettings Function(core.CanvasSettings) fn,
  ) {
    try {
      controller.updateCanvas(label, fn);
    } on ArgumentError catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tStrict(e.message))));
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final canvas = controller.project.canvas;
        return Material(
          key: const Key('canvas-sheet'),
          color: TcColors.carbon800,
          child: ListView(
            padding: const EdgeInsets.all(TcSpacing.md),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(context.t('Canvas'), style: TcType.headline),
                  ),
                  Text(
                    context.t('{0}x{1}', [canvas.width, canvas.height]),
                    style: TcType.bodySecondary,
                  ),
                  IconButton(
                    key: const Key('canvas-reset'),
                    tooltip: context.t('Reset crop/rotate/background/frame'),
                    icon: const Icon(Icons.restart_alt),
                    onPressed: () {
                      controller.resetCanvasDepth();
                      setState(() {});
                    },
                  ),
                  IconButton(
                    tooltip: context.t('Close'),
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Text(
                context.t(
                  'Crop, rotate, flip, background and frame apply to the base clip in preview and export (same render graph). Blur/image backgrounds preview live in the shader; a missing background image shows the labelled FFmpeg graph still instead.',
                ),
                style: TcType.caption,
              ),
              _section('Ratio'),
              Wrap(
                spacing: TcSpacing.xs,
                children: [
                  for (final entry in <String, core.CanvasSettings>{
                    '9:16': core.CanvasSettings.vertical9x16(),
                    '16:9': core.CanvasSettings.horizontal16x9(),
                    '1:1': core.CanvasSettings.square1x1(),
                    '4:5': core.CanvasSettings.portrait4x5(),
                  }.entries)
                    ChoiceChip(
                      key: Key('canvas-ratio-${entry.key}'),
                      label: Text(context.tKnown(entry.key)),
                      selected: canvas.ratio == entry.value.ratio,
                      onSelected: (_) {
                        controller.setCanvasRatio(entry.value);
                        setState(() {});
                      },
                    ),
                  ChoiceChip(
                    key: const Key('canvas-ratio-original'),
                    label: Text(context.t('Original')),
                    selected: canvas.ratio == core.CanvasRatio.original,
                    onSelected: (_) {
                      controller.setCanvasOriginal();
                      setState(() {});
                    },
                  ),
                  ChoiceChip(
                    key: const Key('canvas-ratio-custom'),
                    label: Text(context.t('Custom')),
                    selected: canvas.ratio == core.CanvasRatio.custom,
                    onSelected: (_) => _applyCustom(),
                  ),
                ],
              ),
              const SizedBox(height: TcSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('canvas-custom-width'),
                      controller: _widthField,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: context.t('Custom width'),
                      ),
                    ),
                  ),
                  const SizedBox(width: TcSpacing.sm),
                  Expanded(
                    child: TextField(
                      key: const Key('canvas-custom-height'),
                      controller: _heightField,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: context.t('Custom height'),
                      ),
                    ),
                  ),
                  const SizedBox(width: TcSpacing.sm),
                  FilledButton(
                    key: const Key('canvas-custom-apply'),
                    onPressed: _applyCustom,
                    child: Text(context.t('Apply')),
                  ),
                ],
              ),
              _section('Crop'),
              _slider(
                'Left',
                'canvas-crop-left',
                canvas.cropLeft,
                0,
                0.45,
                (v) => _update('Canvas crop', (c) => c.copyWith(cropLeft: v)),
                format: _pct,
              ),
              _slider(
                'Right',
                'canvas-crop-right',
                canvas.cropRight,
                0,
                0.45,
                (v) => _update('Canvas crop', (c) => c.copyWith(cropRight: v)),
                format: _pct,
              ),
              _slider(
                'Top',
                'canvas-crop-top',
                canvas.cropTop,
                0,
                0.45,
                (v) => _update('Canvas crop', (c) => c.copyWith(cropTop: v)),
                format: _pct,
              ),
              _slider(
                'Bottom',
                'canvas-crop-bottom',
                canvas.cropBottom,
                0,
                0.45,
                (v) => _update('Canvas crop', (c) => c.copyWith(cropBottom: v)),
                format: _pct,
              ),
              _section('Rotate & flip'),
              Wrap(
                spacing: TcSpacing.xs,
                children: [
                  ActionChip(
                    key: const Key('canvas-rotate-left'),
                    avatar: const Icon(Icons.rotate_left, size: 18),
                    label: Text(context.t('90° left')),
                    onPressed: () => _update(
                      'Canvas rotate',
                      (c) => c.copyWith(
                        rotationQuarterTurns: (c.rotationQuarterTurns + 3) % 4,
                      ),
                    ),
                  ),
                  ActionChip(
                    key: const Key('canvas-rotate-right'),
                    avatar: const Icon(Icons.rotate_right, size: 18),
                    label: Text(context.t('90° right')),
                    onPressed: () => _update(
                      'Canvas rotate',
                      (c) => c.copyWith(
                        rotationQuarterTurns: (c.rotationQuarterTurns + 1) % 4,
                      ),
                    ),
                  ),
                  FilterChip(
                    key: const Key('canvas-flip-h'),
                    label: Text(context.t('Flip horizontal')),
                    labelStyle: TextStyle(
                      color: canvas.flipHorizontal
                          ? TcColors.onMatteLemon
                          : TcColors.textSecondary,
                    ),
                    selected: canvas.flipHorizontal,
                    onSelected: (v) => _update(
                      'Canvas flip',
                      (c) => c.copyWith(flipHorizontal: v),
                    ),
                  ),
                  FilterChip(
                    key: const Key('canvas-flip-v'),
                    label: Text(context.t('Flip vertical')),
                    labelStyle: TextStyle(
                      color: canvas.flipVertical
                          ? TcColors.onMatteLemon
                          : TcColors.textSecondary,
                    ),
                    selected: canvas.flipVertical,
                    onSelected: (v) => _update(
                      'Canvas flip',
                      (c) => c.copyWith(flipVertical: v),
                    ),
                  ),
                ],
              ),
              _slider(
                'Fine rotation',
                'canvas-rotation-fine',
                canvas.rotationDegrees,
                -45,
                45,
                (v) => _update(
                  'Canvas rotate',
                  (c) => c.copyWith(rotationDegrees: v),
                ),
                format: (v) => '${v.toStringAsFixed(0)}°',
              ),
              _section('Zoom & pan'),
              _slider(
                'Zoom',
                'canvas-zoom',
                canvas.zoom,
                0.25,
                3,
                (v) => _update('Canvas zoom', (c) => c.copyWith(zoom: v)),
                format: (v) => '${v.toStringAsFixed(2)}x',
              ),
              _slider(
                'Pan X',
                'canvas-pan-x',
                canvas.panX,
                -0.5,
                0.5,
                (v) => _update('Canvas pan', (c) => c.copyWith(panX: v)),
                format: _pct,
              ),
              _slider(
                'Pan Y',
                'canvas-pan-y',
                canvas.panY,
                -0.5,
                0.5,
                (v) => _update('Canvas pan', (c) => c.copyWith(panY: v)),
                format: _pct,
              ),
              _section('Background'),
              Wrap(
                spacing: TcSpacing.xs,
                children: [
                  for (final kind in core.CanvasBackgroundKind.values)
                    ChoiceChip(
                      key: Key('canvas-bg-${kind.name}'),
                      label: Text(switch (kind) {
                        core.CanvasBackgroundKind.colour => 'Colour',
                        core.CanvasBackgroundKind.blur => 'Blur fill',
                        core.CanvasBackgroundKind.image => 'Image',
                      }),
                      selected: canvas.backgroundKind == kind,
                      onSelected: (_) {
                        if (kind == core.CanvasBackgroundKind.image &&
                            canvas.backgroundImagePath == null) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                context.t(
                                  'Enter or pick a background image first',
                                ),
                              ),
                            ),
                          );
                          return;
                        }
                        _update(
                          'Canvas background',
                          (c) => c.copyWith(backgroundKind: kind),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: TcSpacing.sm),
              _swatchRow(
                'Background colour',
                'canvas-bg-colour',
                canvas.backgroundColorArgb,
                (argb) => _update(
                  'Canvas background colour',
                  (c) => c.copyWith(backgroundColorArgb: argb),
                ),
              ),
              _slider(
                'Blur strength',
                'canvas-bg-blur-sigma',
                canvas.backgroundBlurSigma,
                4,
                80,
                (v) => _update(
                  'Canvas background blur',
                  (c) => c.copyWith(backgroundBlurSigma: v),
                ),
                format: (v) => v.toStringAsFixed(0),
              ),
              _slider(
                'Background dim',
                'canvas-bg-dim',
                canvas.backgroundDim,
                0,
                0.9,
                (v) => _update(
                  'Canvas background dim',
                  (c) => c.copyWith(backgroundDim: v),
                ),
                format: _pct,
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('canvas-bg-image-path'),
                      controller: _imageField,
                      decoration: InputDecoration(
                        labelText: context.t('Background image path'),
                      ),
                    ),
                  ),
                  const SizedBox(width: TcSpacing.sm),
                  FilledButton(
                    key: const Key('canvas-bg-image-apply'),
                    onPressed: () {
                      controller.setCanvasBackgroundImage(_imageField.text);
                      setState(() {});
                    },
                    child: Text(context.t('Use image')),
                  ),
                  IconButton(
                    key: const Key('canvas-bg-image-pick'),
                    tooltip: context.t('Pick background image'),
                    icon: const Icon(Icons.photo_library_outlined),
                    onPressed: () async {
                      await controller.pickCanvasBackgroundImage();
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
              _section('Frame border'),
              Wrap(
                spacing: TcSpacing.xs,
                children: [
                  for (final style in core.CanvasFrameStyle.values)
                    ChoiceChip(
                      key: Key('canvas-frame-${style.name}'),
                      label: Text(switch (style) {
                        core.CanvasFrameStyle.none => 'None',
                        core.CanvasFrameStyle.solid => 'Solid',
                        core.CanvasFrameStyle.double => 'Double',
                      }),
                      selected: canvas.frameStyle == style,
                      onSelected: (_) => _update(
                        'Canvas frame',
                        (c) => c.copyWith(
                          frameStyle: style,
                          frameWidthFraction:
                              style != core.CanvasFrameStyle.none &&
                                  c.frameWidthFraction == 0
                              ? 0.02
                              : c.frameWidthFraction,
                        ),
                      ),
                    ),
                ],
              ),
              _slider(
                'Frame width',
                'canvas-frame-width',
                canvas.frameWidthFraction,
                0,
                0.1,
                (v) => _update(
                  'Canvas frame',
                  (c) => c.copyWith(frameWidthFraction: v),
                ),
                format: _pct,
              ),
              _swatchRow(
                'Frame colour',
                'canvas-frame-colour',
                canvas.frameColorArgb,
                (argb) => _update(
                  'Canvas frame colour',
                  (c) => c.copyWith(frameColorArgb: argb),
                ),
              ),
              const SizedBox(height: TcSpacing.lg),
            ],
          ),
        );
      },
    );
  }

  void _applyCustom() {
    final w = int.tryParse(_widthField.text.trim());
    final h = int.tryParse(_heightField.text.trim());
    if (w == null || h == null || w < 16 || h < 16 || w > 7680 || h > 7680) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.t('Custom size must be 16..7680 px per side')),
        ),
      );
      return;
    }
    controller.setCanvasCustom(w, h);
    setState(() {});
  }

  String _pct(double v) => '${(v * 100).toStringAsFixed(0)}%';

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: TcSpacing.lg, bottom: TcSpacing.sm),
    child: Text(context.tKnown(title), style: TcType.title),
  );

  Widget _slider(
    String label,
    String key,
    double value,
    double min,
    double max,
    ValueChanged<double> onCommit, {
    required String Function(double) format,
  }) {
    return _CanvasSlider(
      key: ValueKey('$key-${value.toStringAsFixed(4)}'),
      label: label,
      sliderKey: Key(key),
      value: value.clamp(min, max).toDouble(),
      min: min,
      max: max,
      format: format,
      onCommit: onCommit,
    );
  }

  Widget _swatchRow(
    String label,
    String keyPrefix,
    int selectedArgb,
    ValueChanged<int> onPick,
  ) {
    return Row(
      children: [
        SizedBox(
          width: 128,
          child: Text(context.tKnown(label), style: TcType.body),
        ),
        Expanded(
          child: Wrap(
            spacing: TcSpacing.xs,
            children: [
              for (final entry in _swatches.entries)
                Tooltip(
                  message: context.tKnown(entry.key),
                  child: Semantics(
                    button: true,
                    selected: selectedArgb == entry.value,
                    label: context.tKnown(entry.key),
                    child: InkWell(
                      key: Key('$keyPrefix-${entry.key}'),
                      onTap: () => onPick(entry.value),
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(entry.value),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selectedArgb == entry.value
                                    ? TcColors.matteLemon
                                    : TcColors.outline,
                                width: selectedArgb == entry.value ? 3 : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Slider that drafts locally and commits once on release, so one
/// drag is one undoable command (not one per tick).
class _CanvasSlider extends StatefulWidget {
  const _CanvasSlider({
    super.key,
    required this.label,
    required this.sliderKey,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onCommit,
  });

  final String label;
  final Key sliderKey;
  final double value;
  final double min;
  final double max;
  final String Function(double) format;
  final ValueChanged<double> onCommit;

  @override
  State<_CanvasSlider> createState() => _CanvasSliderState();
}

class _CanvasSliderState extends State<_CanvasSlider> {
  late double _draft = widget.value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 104,
          child: Text(context.tKnown(widget.label), style: TcType.body),
        ),
        Expanded(
          child: Slider(
            key: widget.sliderKey,
            semanticFormatterCallback: (v) =>
                '${context.tKnown(widget.label)} ${widget.format(v)}',
            value: _draft.clamp(widget.min, widget.max).toDouble(),
            min: widget.min,
            max: widget.max,
            onChanged: (v) => setState(() => _draft = v),
            onChangeEnd: widget.onCommit,
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(
            widget.format(_draft),
            style: TcType.bodySecondary,
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}
