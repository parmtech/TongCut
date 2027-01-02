import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';

import '../design/tokens.dart';
import 'beauty_preview.dart';
import 'face_landmarker_service.dart';
import '../l10n/app_locale.dart';

/// Beauty editor panel (K3): presets, per-category strength sliders,
/// makeup/hair colour swatches, before/after (hold + split), and a
/// CPU-reference preview.
///
/// Slice 18: when [frameLoader] yields a real clip frame and a
/// face is detected on-device (MediaPipe Face Landmarker), the
/// preview renders beauty on that frame — the same application
/// path export pre-render uses. No frame / no face / detector
/// unavailable falls back to the labelled synthetic fixture and
/// says so in the panel. Settings commit per clip via [onCommit].
class BeautyPanel extends StatefulWidget {
  const BeautyPanel({
    super.key,
    required this.initialSettings,
    required this.onCommit,
    this.frameLoader,
    this.detector,
  });

  final BeautySettings initialSettings;

  /// Loads a real frame of the selected clip for preview, or null
  /// when none can be extracted (labelled synthetic fallback).
  final Future<RgbaImage?> Function()? frameLoader;

  /// Face detector; null uses the shared MediaPipe detector.
  final BeautyLandmarkDetector? detector;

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

  // Real-frame preview state (slice 18). Null frame = synthetic
  // fallback, labelled by [_previewNote].
  RgbaImage? _realFrame;
  List<FaceLandmarkSet> _realFaces = const [];
  String _previewNote =
      'Preview: synthetic face while your clip frame loads. '
      'Beauty applies on-device in preview and export.';

  bool get _usingRealFrame => _realFrame != null && _realFaces.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadRealFrame();
  }

  Future<void> _loadRealFrame() async {
    final loader = widget.frameLoader;
    if (loader == null) {
      _previewNote =
          'Preview: CPU reference on a synthetic face. '
          'Beauty applies on-device in export on frames with a face.';
      return;
    }
    try {
      final frame = await loader();
      if (!mounted) return;
      if (frame == null) {
        setState(
          () => _previewNote =
              'Could not read a frame from this clip, so the '
              'preview shows a synthetic face. Beauty still '
              'applies in export on frames with a face.',
        );
        return;
      }
      final detection = await (widget.detector ?? sharedBeautyDetector).detect(
        frame,
      );
      if (!mounted) return;
      setState(() {
        if (detection.unavailableReason != null) {
          _previewNote =
              'Face detection is unavailable on this device, so '
              'the preview shows a synthetic face and beauty is '
              'saved but not applied.';
        } else if (detection.faces.isEmpty) {
          final quality = assessBeautyFrameQuality(frame);
          _previewNote =
              'No face detected in this clip frame, so the '
              'preview shows a synthetic face. Beauty still '
              'applies in export on frames with a face.'
              '${quality.label == null ? '' : ' ${quality.label}'}';
        } else {
          _realFrame = frame;
          _realFaces = detection.faces;
          // Slice C: label multi-face / skipped / low-light
          // honestly instead of a generic success note.
          final selection = selectBeautyFaces(
            detection.faces,
            topology: mediaPipeTopology(),
          );
          final quality = assessBeautyFrameQuality(
            frame,
            face: selection.selected.isEmpty ? null : selection.selected.first,
          );
          _previewNote =
              'Preview: your clip frame with on-device face '
              'detection. Beauty applies in preview and export; '
              'frames with no face are left unchanged.'
              '${selection.selected.length > 1 ? ' ${selection.selected.length} faces detected; beauty applies to each.' : ''}'
              '${selection.notes.isEmpty ? '' : ' ${selection.notes.join(' ')}'}'
              '${quality.label == null ? '' : ' ${quality.label}'}';
          _editedBytes = _renderEdited(_settings);
        }
      });
    } on Object {
      if (!mounted) return;
      setState(
        () => _previewNote =
            'Face detection is unavailable on this device, so '
            'the preview shows a synthetic face and beauty is '
            'saved but not applied.',
      );
    }
  }

  Uint8List _renderEdited(BeautySettings settings) {
    if (_usingRealFrame) {
      return encodeBmp(
        applyBeautyToFrame(_realFrame!, settings, faces: _realFaces).image,
      );
    }
    return _renderer.renderEditedBytes(settings);
  }

  void _update(BeautySettings next, {bool commit = false}) {
    setState(() {
      _settings = next;
      _editedBytes = _renderEdited(next);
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
              context.t(_previewNote),
              key: const Key('beauty-honest-note'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.sm),
            _PreviewView(
              original: _usingRealFrame
                  ? encodeBmp(_realFrame!)
                  : _renderer.originalBytes,
              edited: _editedBytes,
              beforeAfter: _beforeAfter,
              synthetic: !_usingRealFrame,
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
                          'Body reshape uses classic on-device segmentation (no body model) — an approximation, best with the whole body visible against a different background.',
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
    required this.synthetic,
  });

  final Uint8List original;
  final Uint8List edited;
  final BeforeAfterState beforeAfter;
  final bool synthetic;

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
              synthetic
                  ? (beforeAfter.mode == BeforeAfterMode.edited
                        ? 'Edited (synthetic)'
                        : 'Original | Edited (synthetic)')
                  : (beforeAfter.mode == BeforeAfterMode.edited
                        ? 'Edited'
                        : 'Original | Edited'),
              key: const Key('beauty-preview-label'),
              style: TcType.caption,
            ),
          ),
        ],
      ),
    );
  }
}
