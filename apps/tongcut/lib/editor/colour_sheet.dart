/// Filters / Adjust sheet (N4a + wheels/layers): filter presets
/// plus the full tongcut_colour grade — adjustment sliders,
/// per-hue HSL, tone curves, lift/gamma/gain colour wheels and
/// `.cube` LUT import/apply — on the selected clip, and
/// adjustment layers (timed grade over every track below) in
/// the Layers tab. When an adjustment clip is selected, every
/// grade tab edits that layer's grade instead of a clip grade.
///
/// Every control commits one undoable command through
/// [EditorController.setSelectedColourGrade] (sliders/curve drags
/// commit on release, like the other tool sheets), stored in clip
/// properties and compiled into the shared preview/export render
/// graph. Honest preview scope is labelled in the sheet: the
/// whole grade previews live in the GPU shader (advanced point
/// parts baked into a lattice texture, vignette/sharpen/grain
/// as shader uniforms; grain pattern is a different sample of
/// the same temporal noise distribution); export applies the
/// same grade via FFmpeg filters (close, not pixel-identical;
/// device GPU parity NOT RUN).
library;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart';

import '../design/tokens.dart';
import '../home/library_packs.dart' show loadLibraryFilters, loadLibraryLuts;
import 'adjustment_layer.dart';
import 'colour_grade.dart';
import 'editor_controller.dart';
import '../l10n/app_locale.dart';

void showColourSheet(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    // Curve points drag vertically; sheet drag would steal it.
    // Close button / barrier dismiss instead.
    enableDrag: false,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: ColourSheet(controller: controller),
    ),
  );
}

enum _Tab { presets, adjust, hsl, curves, wheels, lut, layers }

class ColourSheet extends StatefulWidget {
  const ColourSheet({super.key, required this.controller});

  final EditorController controller;

  @override
  State<ColourSheet> createState() => _ColourSheetState();
}

class _ColourSheetState extends State<ColourSheet> {
  _Tab _tab = _Tab.presets;
  late ColourGradeNode _grade;
  String? _clipId;
  colour.HueBand _band = colour.HueBand.red;
  colour.CurveChannel _channel = colour.CurveChannel.master;
  final _lutPathController = TextEditingController();
  String? _lutMessage;
  bool _lutBusy = false;
  List<assets.FilterPreset> _packFilters = const [];
  List<BundledLut> _luts = bundledLuts;
  double? _layerOpacityDraft;
  String? _packFilterError;

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _grade = controller.selectedColourGrade;
    _clipId = controller.selectedClipId;
    controller.addListener(_onController);
    loadLibraryFilters()
        .then((filters) {
          if (mounted) setState(() => _packFilters = filters);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _packFilterError = '$e');
        });
    // Bundled + installed-pack LUTs (slice 16); bundled list is
    // the honest starting point until the merged catalogue loads.
    loadLibraryLuts()
        .then((luts) {
          if (mounted) setState(() => _luts = luts);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _lutMessage = '$e');
        });
  }

  void _onController() {
    if (!mounted) return;
    // Reload only when selection moves to another clip; our own
    // commits already updated _grade locally.
    if (controller.selectedClipId != _clipId) {
      _clipId = controller.selectedClipId;
      _grade = controller.selectedColourGrade;
    }
    setState(() {});
  }

  @override
  void dispose() {
    controller.removeListener(_onController);
    _lutPathController.dispose();
    super.dispose();
  }

  void _commit(ColourGradeNode grade) {
    setState(() => _grade = grade);
    controller.setSelectedColourGrade(grade);
  }

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    return SafeArea(
      child: Padding(
        key: const Key('colour-sheet'),
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    clip == null
                        ? 'Filters'
                        : isAdjustmentClip(clip)
                        ? 'Filters · Adjustment layer'
                        : 'Filters · ${clip.label}',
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
                'Grade applies in preview and export from the same render graph, live in the shader (HSL, curves, wheels, LUT, layers); export uses FFmpeg filters — close, not pixel-identical. Layers grade every track below them (whole stage incl. overlay/text where the whole-frame pass runs).',
              ),
              key: Key('colour-preview-note'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.sm),
            Wrap(
              spacing: TcSpacing.xs,
              runSpacing: TcSpacing.xs,
              children: [
                for (final tab in _Tab.values)
                  ChoiceChip(
                    key: Key('colour-tab-${tab.name}'),
                    label: Text(switch (tab) {
                      _Tab.presets => 'Presets',
                      _Tab.adjust => 'Adjust',
                      _Tab.hsl => 'HSL',
                      _Tab.curves => 'Curves',
                      _Tab.wheels => 'Wheels',
                      _Tab.lut => 'LUT',
                      _Tab.layers => 'Layers',
                    }),
                    selected: _tab == tab,
                    onSelected: (_) => setState(() => _tab = tab),
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
            Expanded(
              child: SingleChildScrollView(
                // Curves drag vertically; scrolling would steal the
                // gesture, so that tab does not scroll.
                physics: _tab == _Tab.curves || _tab == _Tab.wheels
                    ? const NeverScrollableScrollPhysics()
                    : null,
                child: switch (_tab) {
                  _Tab.presets => _presets(clip),
                  _Tab.adjust => _adjust(),
                  _Tab.hsl => _hsl(),
                  _Tab.curves => _curves(),
                  _Tab.wheels => _wheels(),
                  _Tab.lut => _lut(),
                  _Tab.layers => _layers(),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _presets(core.Clip? clip) {
    final current = clip?.properties['filter'];
    final packId = clip?.properties['packFilterId'];
    final isLayer = isAdjustmentClip(clip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isLayer)
          Text(
            context.t(
              'Adjustment layer selected: render presets apply to video clips; the own pack filters below set this layer\'s grade instead.',
            ),
            key: Key('presets-layer-note'),
            style: TcType.caption,
          ),
        if (!isLayer)
          Wrap(
            spacing: TcSpacing.sm,
            runSpacing: TcSpacing.sm,
            children: [
              ChoiceChip(
                key: const Key('filter-none'),
                label: Text(context.t('None')),
                selected: current == null && packId == null,
                onSelected: (_) {
                  controller.setSelectedFilter(null);
                  _commit(ColourGradeNode());
                },
              ),
              for (final preset in FilterPreset.values)
                ChoiceChip(
                  key: Key('filter-${preset.name}'),
                  label: Text(context.tKnown(preset.name)),
                  selected: current == preset.name,
                  onSelected: (_) => controller.setSelectedFilter(preset.name),
                ),
            ],
          ),
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Own asset pack filters'), style: TcType.label),
        Text(
          context.t(
            'Wedding/Punjabi/business/reel grades generated in-house. Applied through the shared colour grade (saturation, gamma and RGB shifts mapped to grade sliders; hue is approximated by temperature/tint) in preview and export.',
          ),
          key: Key('pack-filter-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        if (_packFilterError != null)
          Text(
            context.t('Pack filters failed to load: {0}', [_packFilterError]),
            key: const Key('pack-filter-error'),
            style: TcType.caption,
          )
        else if (_packFilters.isEmpty)
          Text(context.t('Loading pack filters…'), style: TcType.caption)
        else
          Wrap(
            spacing: TcSpacing.sm,
            runSpacing: TcSpacing.sm,
            children: [
              for (final preset in _packFilters)
                ChoiceChip(
                  key: Key('pack-filter-${preset.id}'),
                  label: Text(context.tKnown(preset.name)),
                  selected: packId == preset.id,
                  onSelected: (_) {
                    final grade = gradeForPackFilter(preset);
                    setState(() => _grade = grade);
                    controller.setSelectedColourGrade(
                      grade,
                      packFilterId: preset.id,
                    );
                  },
                ),
            ],
          ),
      ],
    );
  }

  Widget _sliderRow({
    required String keyName,
    required String label,
    required double value,
    double min = -100,
    double max = 100,
    required ValueChanged<double> onDraft,
    required ValueChanged<double> onCommit,
  }) => Row(
    children: [
      SizedBox(
        width: 104,
        child: Text(context.tKnown(label), style: TcType.label),
      ),
      Expanded(
        child: Slider(
          key: Key(keyName),
          semanticFormatterCallback: (v) =>
              '${context.tKnown(label)} ${v.round()}',
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: 200,
          label: '${value.round()}',
          onChanged: onDraft,
          onChangeEnd: onCommit,
        ),
      ),
      SizedBox(
        width: 40,
        child: Text(
          '${value.round()}',
          style: TcType.caption,
          textAlign: TextAlign.end,
        ),
      ),
    ],
  );

  Widget _adjust() {
    final adj = _grade.adjustment;
    final fields = <(String, String, double, double, double Function(double))>[
      ('brightness', 'Brightness', adj.brightness, -100, (v) => v),
      ('contrast', 'Contrast', adj.contrast, -100, (v) => v),
      ('saturation', 'Saturation', adj.saturation, -100, (v) => v),
      ('exposure', 'Exposure', adj.exposure, -100, (v) => v),
      ('highlights', 'Highlights', adj.highlights, -100, (v) => v),
      ('shadows', 'Shadows', adj.shadows, -100, (v) => v),
      ('temperature', 'Temperature', adj.temperature, -100, (v) => v),
      ('tint', 'Tint', adj.tint, -100, (v) => v),
      ('sharpness', 'Sharpness', adj.sharpness, -100, (v) => v),
      ('vignette', 'Vignette', adj.vignette, -100, (v) => v),
      ('grain', 'Grain', adj.grain, 0, (v) => v),
      ('fade', 'Fade', adj.fade, 0, (v) => v),
    ];
    colour.ColourAdjustment withField(String field, double v) =>
        switch (field) {
          'brightness' => adj.copyWith(brightness: v),
          'contrast' => adj.copyWith(contrast: v),
          'saturation' => adj.copyWith(saturation: v),
          'exposure' => adj.copyWith(exposure: v),
          'highlights' => adj.copyWith(highlights: v),
          'shadows' => adj.copyWith(shadows: v),
          'temperature' => adj.copyWith(temperature: v),
          'tint' => adj.copyWith(tint: v),
          'sharpness' => adj.copyWith(sharpness: v),
          'vignette' => adj.copyWith(vignette: v),
          'grain' => adj.copyWith(grain: v),
          _ => adj.copyWith(fade: v),
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (field, label, value, min, _) in fields)
          _sliderRow(
            keyName: 'adjust-$field',
            label: label,
            value: value,
            min: min,
            onDraft: (v) => setState(
              () => _grade = _grade.copyWith(adjustment: withField(field, v)),
            ),
            onCommit: (v) =>
                _commit(_grade.copyWith(adjustment: withField(field, v))),
          ),
        const SizedBox(height: TcSpacing.sm),
        OutlinedButton.icon(
          key: const Key('colour-reset'),
          onPressed: _grade.isIdentity
              ? null
              : () => _commit(ColourGradeNode()),
          icon: const Icon(Icons.restart_alt),
          label: Text(context.t('Reset whole grade')),
        ),
      ],
    );
  }

  static const _bandColours = <colour.HueBand, Color>{
    colour.HueBand.red: Color(0xFFE53935),
    colour.HueBand.yellow: Color(0xFFFDD835),
    colour.HueBand.green: Color(0xFF43A047),
    colour.HueBand.cyan: Color(0xFF00ACC1),
    colour.HueBand.blue: Color(0xFF1E88E5),
    colour.HueBand.magenta: Color(0xFFD81B60),
  };

  Widget _hsl() {
    final band = _grade.hsl[_band];
    colour.HslBandAdjustment withField(String field, double v) =>
        colour.HslBandAdjustment(
          hue: field == 'hue' ? v : band.hue,
          saturation: field == 'saturation' ? v : band.saturation,
          lightness: field == 'lightness' ? v : band.lightness,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final b in colour.HueBand.values)
              ChoiceChip(
                key: Key('hsl-band-${b.name}'),
                avatar: CircleAvatar(
                  radius: 8,
                  backgroundColor: _bandColours[b],
                ),
                label: Text(context.tKnown(b.name)),
                selected: _band == b,
                onSelected: (_) => setState(() => _band = b),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        for (final (field, label, value) in [
          ('hue', 'Hue', band.hue),
          ('saturation', 'Saturation', band.saturation),
          ('lightness', 'Lightness', band.lightness),
        ])
          _sliderRow(
            keyName: 'hsl-$field',
            label: label,
            value: value,
            onDraft: (v) => setState(
              () => _grade = _grade.copyWith(
                hsl: _grade.hsl.withBand(_band, withField(field, v)),
              ),
            ),
            onCommit: (v) => _commit(
              _grade.copyWith(
                hsl: _grade.hsl.withBand(_band, withField(field, v)),
              ),
            ),
          ),
        OutlinedButton.icon(
          key: const Key('hsl-reset'),
          onPressed: _grade.hsl.isIdentity
              ? null
              : () => _commit(_grade.copyWith(hsl: colour.HslAdjustments())),
          icon: const Icon(Icons.restart_alt),
          label: Text(context.t('Reset HSL')),
        ),
      ],
    );
  }

  List<colour.CurvePoint> _curvePoints() {
    final curve = _grade.curves[_channel];
    if (curve == null || curve.isIdentity) {
      return [
        for (final x in [0.0, 0.25, 0.5, 0.75, 1.0]) colour.CurvePoint(x, x),
      ];
    }
    return curve.points;
  }

  void _setCurve(List<colour.CurvePoint> points, {required bool commit}) {
    final curve = colour.ToneCurve(points);
    final curves = colour.CurveSet(
      master: _channel == colour.CurveChannel.master
          ? curve
          : _grade.curves.master,
      red: _channel == colour.CurveChannel.red ? curve : _grade.curves.red,
      green: _channel == colour.CurveChannel.green
          ? curve
          : _grade.curves.green,
      blue: _channel == colour.CurveChannel.blue ? curve : _grade.curves.blue,
    );
    if (commit) {
      _commit(_grade.copyWith(curves: curves));
    } else {
      setState(() => _grade = _grade.copyWith(curves: curves));
    }
  }

  Widget _curves() {
    final points = _curvePoints();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final c in colour.CurveChannel.values)
              ChoiceChip(
                key: Key('curve-channel-${c.name}'),
                label: Text(context.tKnown(c.name)),
                selected: _channel == c,
                onSelected: (_) => setState(() => _channel = c),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t(
            'Drag points to shape the curve. Endpoints move vertically only.',
          ),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        AspectRatio(
          aspectRatio: 1.4,
          child: _CurveEditor(
            key: const Key('curve-editor'),
            points: points,
            channel: _channel,
            onDraft: (pts) => _setCurve(pts, commit: false),
            onCommit: (pts) => _setCurve(pts, commit: true),
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        OutlinedButton.icon(
          key: const Key('curve-reset'),
          onPressed: _grade.curves.isIdentity
              ? null
              : () => _commit(_grade.copyWith(curves: const colour.CurveSet())),
          icon: const Icon(Icons.restart_alt),
          label: Text(context.t('Reset curves')),
        ),
      ],
    );
  }

  colour.ColourWheels _withWheel(String band, colour.ColourWheel wheel) {
    final wheels = _grade.wheels;
    return colour.ColourWheels(
      lift: band == 'lift' ? wheel : wheels.lift,
      gamma: band == 'gamma' ? wheel : wheels.gamma,
      gain: band == 'gain' ? wheel : wheels.gain,
      preserveLightness: wheels.preserveLightness,
    );
  }

  Widget _wheels() {
    final wheels = _grade.wheels;
    final bands = <(String, String, String, colour.ColourWheel)>[
      ('lift', 'Lift', 'shadows', wheels.lift),
      ('gamma', 'Gamma', 'midtones', wheels.gamma),
      ('gain', 'Gain', 'highlights', wheels.gain),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.t(
            'Drag inside a wheel to push that band toward a colour; the slider lifts/drops the band. Export: one FFmpeg colorbalance; preview: same wheels live in the shader grade — close, not pixel-identical.',
          ),
          key: Key('wheels-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            final wheelSize = constraints.maxWidth >= 560 ? 150.0 : 88.0;
            return Wrap(
              spacing: TcSpacing.md,
              runSpacing: TcSpacing.md,
              alignment: WrapAlignment.center,
              children: [
                for (final (band, label, subLabel, wheel) in bands)
                  SizedBox(
                    width: wheelSize + 16,
                    child: Column(
                      children: [
                        _ColourWheelPad(
                          key: Key('wheel-$band'),
                          wheel: wheel,
                          size: wheelSize,
                          onDraft: (w) => setState(
                            () => _grade = _grade.copyWith(
                              wheels: _withWheel(band, w),
                            ),
                          ),
                          onCommit: (w) => _commit(
                            _grade.copyWith(wheels: _withWheel(band, w)),
                          ),
                        ),
                        const SizedBox(height: TcSpacing.xs),
                        Text(context.tKnown(label), style: TcType.label),
                        Text(context.tKnown(subLabel), style: TcType.caption),
                        Text(
                          context.t('x {0} · y {1}', [
                            wheel.x.toStringAsFixed(2),
                            wheel.y.toStringAsFixed(2),
                          ]),
                          key: Key('wheel-$band-readout'),
                          style: TcType.caption,
                        ),
                        Slider(
                          key: Key('wheel-$band-luminance'),
                          value: wheel.luminance * 100,
                          min: -100,
                          max: 100,
                          divisions: 200,
                          label: '${(wheel.luminance * 100).round()}',
                          onChanged: (v) => setState(
                            () => _grade = _grade.copyWith(
                              wheels: _withWheel(
                                band,
                                colour.ColourWheel(
                                  x: wheel.x,
                                  y: wheel.y,
                                  luminance: v / 100,
                                ),
                              ),
                            ),
                          ),
                          onChangeEnd: (v) => _commit(
                            _grade.copyWith(
                              wheels: _withWheel(
                                band,
                                colour.ColourWheel(
                                  x: wheel.x,
                                  y: wheel.y,
                                  luminance: v / 100,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Text(context.t('Luminance'), style: TcType.caption),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        SwitchListTile(
          key: const Key('wheels-preserve-lightness'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.t('Preserve lightness'), style: TcType.label),
          subtitle: Text(
            context.t(
              'FFmpeg colorbalance pl flag: recolour without shifting the band lightness as much.',
            ),
            style: TcType.caption,
          ),
          value: wheels.preserveLightness,
          onChanged: (v) => _commit(
            _grade.copyWith(
              wheels: colour.ColourWheels(
                lift: wheels.lift,
                gamma: wheels.gamma,
                gain: wheels.gain,
                preserveLightness: v,
              ),
            ),
          ),
        ),
        OutlinedButton.icon(
          key: const Key('wheels-reset'),
          onPressed: wheels.isIdentity
              ? null
              : () => _commit(_grade.copyWith(wheels: colour.ColourWheels())),
          icon: const Icon(Icons.restart_alt),
          label: Text(context.t('Reset wheels')),
        ),
      ],
    );
  }

  Widget _layers() {
    final layers = controller.adjustmentClips;
    final selected = controller.selectedClip;
    final settings = controller.selectedAdjustmentLayer;
    final opacity = _layerOpacityDraft ?? settings?.opacity ?? 1;
    String rangeLabel(core.Clip clip) {
      String fmt(Duration d) =>
          '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
      return '${fmt(clip.start)}–${fmt(clip.end)}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.t(
            'An adjustment layer grades every track below it for its range — one grade over many clips. Shape the selected layer with Adjust / HSL / Curves / Wheels / LUT; trim or move its timeline clip to retime it. Export blends at the layer opacity, gated to its range; preview grades the base composite.',
          ),
          key: Key('layers-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        FilledButton.icon(
          key: const Key('layer-add'),
          onPressed: () {
            controller.addAdjustmentLayerClip();
            setState(() => _layerOpacityDraft = null);
          },
          icon: const Icon(Icons.layers_outlined),
          label: Text(context.t('Add adjustment layer at playhead')),
        ),
        const SizedBox(height: TcSpacing.md),
        if (layers.isEmpty)
          Text(
            context.t('No adjustment layers yet.'),
            key: Key('layers-empty'),
            style: TcType.body,
          )
        else
          for (final clip in layers)
            ListTile(
              key: Key('layer-${clip.id}'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.layers_outlined),
              title: Text(context.tKnown(clip.label), style: TcType.label),
              subtitle: Text(
                context.t('{0} · {1}opacity {2}%', [
                  rangeLabel(clip),
                  adjustmentLayerForClipOrNull(clip)?.enabled == false
                      ? context.t('disabled · ')
                      : '',
                  ((adjustmentLayerForClipOrNull(clip)?.opacity ?? 1) * 100)
                      .round(),
                ]),
                style: TcType.caption,
              ),
              selected: selected?.id == clip.id,
              onTap: () {
                controller.selectClip(clip.id);
                setState(() => _layerOpacityDraft = null);
              },
            ),
        if (settings != null && selected != null) ...[
          const SizedBox(height: TcSpacing.sm),
          _sliderRow(
            keyName: 'layer-opacity',
            label: context.t('Opacity'),
            value: opacity * 100,
            min: 0,
            onDraft: (v) => setState(() => _layerOpacityDraft = v / 100),
            onCommit: (v) {
              controller.setSelectedAdjustmentLayer(opacity: v / 100);
              setState(() => _layerOpacityDraft = null);
            },
          ),
          SwitchListTile(
            key: const Key('layer-enabled'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('Layer enabled'), style: TcType.label),
            value: settings.enabled,
            onChanged: (v) => controller.setSelectedAdjustmentLayer(enabled: v),
          ),
          Wrap(
            spacing: TcSpacing.sm,
            children: [
              OutlinedButton.icon(
                key: const Key('layer-reset-grade'),
                onPressed: settings.grade.isIdentity
                    ? null
                    : () => _commit(ColourGradeNode()),
                icon: const Icon(Icons.restart_alt),
                label: Text(context.t('Reset layer grade')),
              ),
              OutlinedButton.icon(
                key: const Key('layer-delete'),
                onPressed: () {
                  controller.deleteClip(selected.id);
                  setState(() => _layerOpacityDraft = null);
                },
                icon: const Icon(Icons.delete_outline),
                label: Text(context.t('Delete layer')),
              ),
            ],
          ),
        ] else if (layers.isNotEmpty)
          Text(
            context.t('Select a layer above to edit its opacity and grade.'),
            style: TcType.caption,
          ),
      ],
    );
  }

  Widget _lut() {
    final hasLut = _grade.lutPath != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.t('Bundled LUTs (own starter pack)'), style: TcType.label),
        const SizedBox(height: TcSpacing.xs),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final bundled in _luts)
              ChoiceChip(
                key: Key('lut-bundled-${bundled.id}'),
                label: Text(context.tKnown(bundled.name)),
                selected: hasLut && _grade.lutName == bundled.name,
                onSelected: _lutBusy
                    ? null
                    : (_) async {
                        setState(() {
                          _lutBusy = true;
                          _lutMessage = null;
                        });
                        final ok = await controller.applyBundledLut(
                          bundled,
                          intensity: _grade.lutIntensity,
                        );
                        if (!mounted) return;
                        setState(() {
                          _lutBusy = false;
                          _grade = controller.selectedColourGrade;
                          _lutMessage = ok
                              ? 'LUT "${bundled.name}" applied.'
                              : controller.status;
                        });
                      },
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Text(
          hasLut
              ? 'Current: ${_grade.lutName ?? _grade.lutPath}'
              : 'No LUT applied.',
          key: const Key('lut-current'),
          style: TcType.body,
        ),
        if (hasLut) ...[
          _sliderRow(
            keyName: 'lut-intensity',
            label: context.t('Intensity'),
            value: _grade.lutIntensity * 100,
            min: 0,
            onDraft: (v) =>
                setState(() => _grade = _grade.copyWith(lutIntensity: v / 100)),
            onCommit: (v) => _commit(_grade.copyWith(lutIntensity: v / 100)),
          ),
          OutlinedButton.icon(
            key: const Key('lut-remove'),
            onPressed: () => _commit(_grade.copyWith(clearLut: true)),
            icon: const Icon(Icons.delete_outline),
            label: Text(context.t('Remove LUT')),
          ),
        ],
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Import .cube LUT'), style: TcType.label),
        const SizedBox(height: TcSpacing.xs),
        TextField(
          key: const Key('lut-import-path'),
          controller: _lutPathController,
          decoration: InputDecoration(
            labelText: context.t('.cube file path'),
            hintText: '/home/you/luts/my-look.cube',
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton.icon(
              key: const Key('lut-import'),
              onPressed: _lutBusy
                  ? null
                  : () async {
                      setState(() {
                        _lutBusy = true;
                        _lutMessage = null;
                      });
                      final ok = await controller.importLut(
                        _lutPathController.text,
                        intensity: _grade.lutIntensity == 0
                            ? 1
                            : _grade.lutIntensity,
                      );
                      if (!mounted) return;
                      setState(() {
                        _lutBusy = false;
                        _grade = controller.selectedColourGrade;
                        _lutMessage = controller.status;
                        if (ok) _lutPathController.clear();
                      });
                    },
              icon: const Icon(Icons.file_open_outlined),
              label: Text(context.t('Import LUT')),
            ),
            if (controller.canPickMedia)
              OutlinedButton.icon(
                key: const Key('lut-pick'),
                onPressed: _lutBusy
                    ? null
                    : () async {
                        setState(() => _lutBusy = true);
                        await controller.importLutFromPicker();
                        if (!mounted) return;
                        setState(() {
                          _lutBusy = false;
                          _grade = controller.selectedColourGrade;
                          _lutMessage = controller.status;
                        });
                      },
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(context.t('Files')),
              ),
          ],
        ),
        if (_lutMessage != null) ...[
          const SizedBox(height: TcSpacing.sm),
          Text(
            context.tStrict(_lutMessage!),
            key: const Key('lut-message'),
            style: TcType.caption,
          ),
        ],
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t(
            'Imported LUTs are validated and copied into app storage; malformed files are rejected with the parser error and nothing is applied.',
          ),
          style: TcType.caption,
        ),
      ],
    );
  }
}

/// Draggable tone-curve editor: grid, PCHIP curve line, points.
/// Interior points drag in x (kept strictly between neighbours)
/// and y; endpoints drag in y only.
class _CurveEditor extends StatefulWidget {
  const _CurveEditor({
    super.key,
    required this.points,
    required this.channel,
    required this.onDraft,
    required this.onCommit,
  });

  final List<colour.CurvePoint> points;
  final colour.CurveChannel channel;
  final ValueChanged<List<colour.CurvePoint>> onDraft;
  final ValueChanged<List<colour.CurvePoint>> onCommit;

  @override
  State<_CurveEditor> createState() => _CurveEditorState();
}

class _CurveEditorState extends State<_CurveEditor> {
  int? _dragIndex;

  List<colour.CurvePoint> _moved(Offset local, Size size) {
    final index = _dragIndex!;
    final points = List<colour.CurvePoint>.of(widget.points);
    final y = (1 - local.dy / size.height).clamp(0.0, 1.0);
    var x = points[index].x;
    if (index > 0 && index < points.length - 1) {
      final low = points[index - 1].x + 0.02;
      final high = points[index + 1].x - 0.02;
      x = (local.dx / size.width).clamp(low, high);
    }
    points[index] = colour.CurvePoint(x, y);
    return points;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          key: const Key('curve-gesture'),
          // CustomPaint is not hit-testable by itself.
          behavior: HitTestBehavior.opaque,
          onPanStart: (details) {
            var best = 0;
            var bestDist = double.infinity;
            for (var i = 0; i < widget.points.length; i++) {
              final p = widget.points[i];
              final pos = Offset(p.x * size.width, (1 - p.y) * size.height);
              final dist = (pos - details.localPosition).distance;
              if (dist < bestDist) {
                bestDist = dist;
                best = i;
              }
            }
            _dragIndex = best;
            widget.onDraft(_moved(details.localPosition, size));
          },
          onPanUpdate: (details) {
            if (_dragIndex == null) return;
            widget.onDraft(_moved(details.localPosition, size));
          },
          onPanEnd: (_) {
            if (_dragIndex == null) return;
            _dragIndex = null;
            widget.onCommit(widget.points);
          },
          child: CustomPaint(
            size: size,
            painter: _CurvePainter(
              points: widget.points,
              channel: widget.channel,
            ),
          ),
        );
      },
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({required this.points, required this.channel});

  final List<colour.CurvePoint> points;
  final colour.CurveChannel channel;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = TcColors.carbon700;
    canvas.drawRect(Offset.zero & size, bg);
    final grid = Paint()
      ..color = TcColors.carbon500
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final dx = size.width * i / 4;
      final dy = size.height * i / 4;
      canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), grid);
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), grid);
    }
    // Identity diagonal.
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, 0),
      Paint()
        ..color = TcColors.textMuted
        ..strokeWidth = 1,
    );
    final curve = colour.ToneCurve(points);
    final lineColor = switch (channel) {
      colour.CurveChannel.master => TcColors.matteLemon,
      colour.CurveChannel.red => const Color(0xFFE53935),
      colour.CurveChannel.green => const Color(0xFF43A047),
      colour.CurveChannel.blue => const Color(0xFF1E88E5),
    };
    final path = Path();
    for (var i = 0; i <= 64; i++) {
      final x = i / 64;
      final pos = Offset(x * size.width, (1 - curve.evaluate(x)) * size.height);
      if (i == 0) {
        path.moveTo(pos.dx, pos.dy);
      } else {
        path.lineTo(pos.dx, pos.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = lineColor
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke,
    );
    for (final p in points) {
      final pos = Offset(p.x * size.width, (1 - p.y) * size.height);
      canvas.drawCircle(pos, 9, Paint()..color = lineColor);
      canvas.drawCircle(
        pos,
        9,
        Paint()
          ..color = TcColors.carbon900
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_CurvePainter old) =>
      old.points != points || old.channel != channel;
}

/// One lift/gamma/gain wheel: a hue disc (own painter — sweep of
/// hues around red at 0°, green at 120°, blue at 240°, matching
/// the package's channel directions) with a draggable puck.
/// Drafts on pan, commits one undoable command on release;
/// double-tap recentres. Screen-reader label carries the
/// position; the luminance slider beside it is the accessible
/// fine control.
class _ColourWheelPad extends StatelessWidget {
  const _ColourWheelPad({
    super.key,
    required this.wheel,
    required this.size,
    required this.onDraft,
    required this.onCommit,
  });

  final colour.ColourWheel wheel;
  final double size;
  final ValueChanged<colour.ColourWheel> onDraft;
  final ValueChanged<colour.ColourWheel> onCommit;

  colour.ColourWheel _at(Offset local) {
    final centre = size / 2;
    var dx = (local.dx - centre) / centre;
    // Screen y grows downward; wheel +y is toward green (up).
    var dy = (centre - local.dy) / centre;
    final lengthSquared = dx * dx + dy * dy;
    if (lengthSquared > 1) {
      // Clamp onto the unit disc.
      final scale = 1 / _sqrt(lengthSquared);
      dx *= scale;
      dy *= scale;
    }
    return colour.ColourWheel(
      x: dx.clamp(-1.0, 1.0).toDouble(),
      y: dy.clamp(-1.0, 1.0).toDouble(),
      luminance: wheel.luminance,
    );
  }

  static double _sqrt(double v) {
    var guess = v > 1 ? v / 2 : 1.0;
    for (var i = 0; i < 8; i++) {
      guess = (guess + v / guess) / 2;
    }
    return guess;
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: context.t(
        'Colour wheel, x {0}, y {1}. Drag to push the band toward a colour; double-tap to recentre.',
        [wheel.x.toStringAsFixed(2), wheel.y.toStringAsFixed(2)],
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) => onDraft(_at(d.localPosition)),
        onPanUpdate: (d) => onDraft(_at(d.localPosition)),
        onPanEnd: (_) => onCommit(wheel),
        onDoubleTap: () =>
            onCommit(colour.ColourWheel(luminance: wheel.luminance)),
        child: CustomPaint(
          size: Size(size, size),
          painter: _ColourWheelPainter(wheel: wheel),
        ),
      ),
    );
  }
}

class _ColourWheelPainter extends CustomPainter {
  _ColourWheelPainter({required this.wheel});

  final colour.ColourWheel wheel;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final rect = Rect.fromCircle(center: centre, radius: radius);
    // Hue sweep: red 0°, yellow 60°, green 120°, cyan 180°,
    // blue 240°, magenta 300° (screen angle grows clockwise,
    // wheel +y up, so green sits upper-left as in the model).
    final sweep = SweepGradient(
      colors: const [
        Color(0xFFE53935),
        Color(0xFFD81B60),
        Color(0xFF1E88E5),
        Color(0xFF00ACC1),
        Color(0xFF43A047),
        Color(0xFFFDD835),
        Color(0xFFE53935),
      ],
      stops: const [0, 1 / 6, 2 / 6, 3 / 6, 4 / 6, 5 / 6, 1],
    );
    canvas.drawCircle(
      centre,
      radius,
      Paint()..shader = sweep.createShader(rect),
    );
    // Neutral centre fading out, so centre = no cast.
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            TcColors.carbon600.withValues(alpha: 0.95),
            TcColors.carbon600.withValues(alpha: 0),
          ],
          stops: const [0, 0.85],
        ).createShader(rect),
    );
    canvas.drawCircle(
      centre,
      radius - 1,
      Paint()
        ..color = TcColors.outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    // Crosshair through the centre.
    final cross = Paint()
      ..color = TcColors.textMuted.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(centre.dx - radius, centre.dy),
      Offset(centre.dx + radius, centre.dy),
      cross,
    );
    canvas.drawLine(
      Offset(centre.dx, centre.dy - radius),
      Offset(centre.dx, centre.dy + radius),
      cross,
    );
    final puck = Offset(
      centre.dx + wheel.x * radius,
      centre.dy - wheel.y * radius,
    );
    canvas.drawCircle(puck, 9, Paint()..color = TcColors.matteLemon);
    canvas.drawCircle(
      puck,
      9,
      Paint()
        ..color = TcColors.carbon900
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_ColourWheelPainter old) => old.wheel != wheel;
}
