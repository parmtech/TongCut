/// N4d Effects-sheet sections: PiP overlay add, mask, chroma key,
/// blend modes, PiP placement, stabilization, optical-flow slow
/// motion, and the honest motion-tracking NOT RUN label.
///
/// Every control commits through
/// [EditorController.setSelectedTrackEffects] (one undoable
/// command per commit) using the clip properties in
/// track_effects.dart, so the preview layer list/outline and the
/// export filtergraph read the same stored state. Base-clip
/// mask/chroma preview in the shader (chroma despill previews as
/// a labelled FFmpeg graph still); overlay blend/PiP/stabilize
/// are outlined in preview and applied in export.
library;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../design/tokens.dart';
import 'editor_controller.dart';
import 'track_effects.dart';

class _FxNote extends StatelessWidget {
  const _FxNote(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: TcSpacing.sm),
    child: Text(text, style: TcType.caption),
  );
}

class _FxTitle extends StatelessWidget {
  const _FxTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: TcSpacing.md, bottom: TcSpacing.xs),
    child: Text(text, style: TcType.title),
  );
}

/// Slider that drafts locally and commits once on release, so a
/// drag is one undoable command, not dozens.
class _FxSlider extends StatefulWidget {
  const _FxSlider({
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
  State<_FxSlider> createState() => _FxSliderState();
}

class _FxSliderState extends State<_FxSlider> {
  double? _draft;

  @override
  Widget build(BuildContext context) {
    final value = (_draft ?? widget.value).clamp(widget.min, widget.max);
    final shown = widget.format?.call(value) ?? value.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${widget.label} $shown', style: TcType.label),
        Slider(
          key: widget.sliderKey,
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

/// Add an imported video/image as a PiP overlay clip at the
/// playhead. Shown regardless of selection.
class PipAddSection extends StatelessWidget {
  const PipAddSection({required this.controller, super.key});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final assets = [
      for (final asset in controller.mediaBin)
        if (asset.kind != media.MediaKind.audio) asset,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _FxTitle('Overlay / picture-in-picture'),
        const _FxNote(
          'Add an imported clip as a PiP overlay at the playhead, '
          'then mask, key, blend or place it below.',
        ),
        if (assets.isEmpty)
          const _FxNote(
            'Import a video or image first; it will appear here '
            'to add as an overlay.',
          )
        else
          for (final asset in assets)
            ListTile(
              dense: true,
              title: Text(
                asset.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(asset.kind.name, style: TcType.caption),
              trailing: FilledButton.tonal(
                key: Key('pip-add-${asset.id}'),
                onPressed: () => controller.addOverlayClipFromBin(asset.id),
                child: const Text('Add as PiP'),
              ),
            ),
      ],
    );
  }
}

/// Mask/chroma/blend/PiP/stabilize/optical-flow controls for the
/// selected clip, plus the tracking NOT RUN label.
class TrackEffectsSection extends StatelessWidget {
  const TrackEffectsSection({required this.controller, super.key});

  final EditorController controller;

  void _commit(ClipTrackEffects next) =>
      controller.setSelectedTrackEffects(next);

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final track = clip == null ? null : controller.trackOfClip(clip.id);
    final isVideo = track?.type == core.TrackType.video;
    final isOverlay =
        track?.type == core.TrackType.overlay ||
        (track?.type == core.TrackType.sticker && clip?.mediaId != null);
    if (clip == null || (!isVideo && !isOverlay)) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FxTitle('Mask / chroma / blend / stabilize'),
          _FxNote(
            'Select a video or overlay clip to mask, key, blend, '
            'place as PiP, or stabilize it.',
          ),
          _TrackingNote(),
        ],
      );
    }
    final fx = controller.selectedTrackEffects;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _FxTitle('Mask / chroma / blend / stabilize'),
        const _FxNote(
          'Applied in export (geq mask, chromakey+despill, blend, '
          'deshake, minterpolate). Base-clip mask/chroma preview '
          'in the shader (despill: labelled FFmpeg graph still); '
          'overlay blend/PiP/stabilize are outlined in preview.',
        ),
        _maskControls(fx),
        _chromaControls(fx),
        if (isOverlay) ...[
          _blendControls(fx),
          _pipControls(clip, fx),
        ] else
          const _FxNote(
            'Blend modes and PiP placement composite an overlay '
            'over the base — select an overlay clip for those.',
          ),
        _stabilizeControls(fx),
        _opticalControls(clip, fx),
        const _TrackingNote(),
        OutlinedButton(
          key: const Key('fx-clear-all'),
          onPressed: fx.isIdentity
              ? null
              : () => _commit(const ClipTrackEffects()),
          child: const Text('Clear mask/chroma/blend/PiP/stabilize'),
        ),
      ],
    );
  }

  Widget _maskControls(ClipTrackEffects fx) {
    final mask = fx.mask;
    final type = mask?.toJson()['type'] as String? ?? 'none';
    double sizeOf(colour.Mask m) => switch (m) {
      colour.LinearMask() => m.position,
      colour.CircleMask() => m.radiusX,
      colour.RectMask() => m.width,
    };
    double angleOf(colour.Mask m) => switch (m) {
      colour.LinearMask() => m.angleDegrees,
      colour.CircleMask() => m.rotationDegrees,
      colour.RectMask() => m.rotationDegrees,
    };
    colour.Mask resized(colour.Mask m, double size) => switch (m) {
      colour.LinearMask() => colour.LinearMask(
        angleDegrees: m.angleDegrees,
        position: size.clamp(0, 1).toDouble(),
        feather: m.feather,
        invert: m.invert,
      ),
      colour.CircleMask() => colour.CircleMask(
        centreX: m.centreX,
        centreY: m.centreY,
        radiusX: size.clamp(0.02, 1).toDouble(),
        radiusY: size.clamp(0.02, 1).toDouble(),
        rotationDegrees: m.rotationDegrees,
        feather: m.feather,
        invert: m.invert,
      ),
      colour.RectMask() => colour.RectMask(
        centreX: m.centreX,
        centreY: m.centreY,
        width: size.clamp(0.05, 1).toDouble(),
        height: (size * 0.75).clamp(0.05, 1).toDouble(),
        cornerRadius: m.cornerRadius > size * 0.375
            ? size * 0.375
            : m.cornerRadius,
        rotationDegrees: m.rotationDegrees,
        feather: m.feather,
        invert: m.invert,
      ),
    };
    colour.Mask rotated(colour.Mask m, double angle) => switch (m) {
      colour.LinearMask() => colour.LinearMask(
        angleDegrees: angle,
        position: m.position,
        feather: m.feather,
        invert: m.invert,
      ),
      colour.CircleMask() => colour.CircleMask(
        centreX: m.centreX,
        centreY: m.centreY,
        radiusX: m.radiusX,
        radiusY: m.radiusY,
        rotationDegrees: angle,
        feather: m.feather,
        invert: m.invert,
      ),
      colour.RectMask() => colour.RectMask(
        centreX: m.centreX,
        centreY: m.centreY,
        width: m.width,
        height: m.height,
        cornerRadius: m.cornerRadius,
        rotationDegrees: angle,
        feather: m.feather,
        invert: m.invert,
      ),
    };
    colour.Mask withFeatherInvert(
      colour.Mask m, {
      double? feather,
      bool? invert,
    }) {
      final json = {...m.toJson()};
      if (feather != null) json['feather'] = feather;
      if (invert != null) json['invert'] = invert;
      return colour.Mask.fromJson(json);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Mask', style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final t in const ['none', 'linear', 'circle', 'rect'])
              ChoiceChip(
                key: Key('fx-mask-$t'),
                label: Text(t),
                selected: type == t,
                onSelected: (_) => _commit(
                  t == 'none'
                      ? fx.copyWith(clearMask: true)
                      : fx.copyWith(mask: defaultMask(t)),
                ),
              ),
          ],
        ),
        if (mask != null) ...[
          _FxSlider(
            sliderKey: const Key('fx-mask-size'),
            label: type == 'linear' ? 'Position' : 'Size',
            value: sizeOf(mask),
            min: 0.05,
            max: 1,
            divisions: 38,
            onCommit: (v) => _commit(fx.copyWith(mask: resized(mask, v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-mask-feather'),
            label: 'Feather',
            value: mask.feather,
            min: 0,
            max: 0.5,
            divisions: 50,
            onCommit: (v) =>
                _commit(fx.copyWith(mask: withFeatherInvert(mask, feather: v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-mask-angle'),
            label: 'Angle',
            value: angleOf(mask),
            min: -90,
            max: 90,
            divisions: 36,
            format: (v) => '${v.toStringAsFixed(0)}°',
            onCommit: (v) => _commit(fx.copyWith(mask: rotated(mask, v))),
          ),
          SwitchListTile(
            key: const Key('fx-mask-invert'),
            dense: true,
            title: const Text('Invert mask'),
            value: mask.invert,
            onChanged: (v) =>
                _commit(fx.copyWith(mask: withFeatherInvert(mask, invert: v))),
          ),
        ],
      ],
    );
  }

  Widget _chromaControls(ClipTrackEffects fx) {
    final chroma = fx.chromaKey;
    const keyColours = <String, colour.RgbColor>{
      'green': colour.RgbColor(0, 255, 0),
      'blue': colour.RgbColor(0, 0, 255),
      'red': colour.RgbColor(255, 0, 0),
    };
    colour.ChromaKey rebuild(
      colour.ChromaKey c, {
      colour.RgbColor? keyColor,
      double? similarity,
      double? blend,
      double? spill,
    }) => colour.ChromaKey(
      keyColor: keyColor ?? c.keyColor,
      similarity: similarity ?? c.similarity,
      blend: blend ?? c.blend,
      spill: spill ?? c.spill,
      spillType: c.spillType,
      spillExpand: c.spillExpand,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('fx-chroma-toggle'),
          dense: true,
          title: const Text('Chroma key (green/blue screen)'),
          subtitle: const Text(
            'Keys the colour to transparency in export; despill '
            'cleans edge spill.',
            style: TcType.caption,
          ),
          value: chroma != null,
          onChanged: (v) => _commit(
            v
                ? fx.copyWith(chromaKey: defaultChromaKey())
                : fx.copyWith(clearChromaKey: true),
          ),
        ),
        if (chroma != null) ...[
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              for (final entry in keyColours.entries)
                ChoiceChip(
                  key: Key('fx-chroma-${entry.key}'),
                  avatar: CircleAvatar(
                    radius: 8,
                    backgroundColor: Color.fromARGB(
                      255,
                      entry.value.r,
                      entry.value.g,
                      entry.value.b,
                    ),
                  ),
                  label: Text(entry.key),
                  selected: chroma.keyColor == entry.value,
                  onSelected: (_) => _commit(
                    fx.copyWith(
                      chromaKey: rebuild(
                        chroma,
                        keyColor: entry.value,
                        // Red keys have no despill screen; keep the
                        // export honest by zeroing spill for red.
                        spill: entry.key == 'red' ? 0 : chroma.spill,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          _FxSlider(
            sliderKey: const Key('fx-chroma-similarity'),
            label: 'Similarity',
            value: chroma.similarity,
            min: 0.01,
            max: 0.6,
            divisions: 59,
            onCommit: (v) =>
                _commit(fx.copyWith(chromaKey: rebuild(chroma, similarity: v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-chroma-blend'),
            label: 'Edge blend',
            value: chroma.blend,
            min: 0,
            max: 0.5,
            divisions: 50,
            onCommit: (v) =>
                _commit(fx.copyWith(chromaKey: rebuild(chroma, blend: v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-chroma-spill'),
            label: 'Despill',
            value: chroma.spill,
            min: 0,
            max: 1,
            divisions: 20,
            onCommit: (v) =>
                _commit(fx.copyWith(chromaKey: rebuild(chroma, spill: v))),
          ),
        ],
      ],
    );
  }

  Widget _blendControls(ClipTrackEffects fx) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Blend mode (over base)', style: TcType.label),
        const _FxNote(
          'Needs a static, unrotated overlay box; cannot combine '
          'with chroma key (blend ignores alpha).',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final mode in uiBlendModes)
              ChoiceChip(
                key: Key('fx-blend-${mode.name}'),
                label: Text(mode.name),
                selected: fx.blendMode == mode,
                onSelected: (_) => _commit(fx.copyWith(blendMode: mode)),
              ),
          ],
        ),
        _FxSlider(
          sliderKey: const Key('fx-blend-opacity'),
          label: 'Blend opacity',
          value: fx.blendOpacity,
          min: 0,
          max: 1,
          divisions: 20,
          onCommit: (v) => _commit(fx.copyWith(blendOpacity: v)),
        ),
      ],
    );
  }

  Widget _pipControls(core.Clip clip, ClipTrackEffects fx) {
    // Exact PiP height from source aspect (inCorner defaults to
    // 16:9, which misplaces bottom corners for other aspects).
    double? heightFor(double widthFraction) {
      final asset = clip.mediaId == null
          ? null
          : controller.binById[clip.mediaId];
      final canvas = controller.project.canvas;
      final sourceW = asset?.probe.displayWidth;
      final sourceH = asset?.probe.displayHeight;
      if (sourceW == null || sourceH == null || sourceW <= 0) return null;
      return widthFraction * canvas.width * sourceH / sourceW / canvas.height;
    }

    final pip = fx.pip;
    colour.PipTransform rebuild(
      colour.PipTransform p, {
      double? widthFraction,
      double? opacity,
      double? cornerRadiusFraction,
    }) => colour.PipTransform(
      x: p.x,
      y: p.y,
      widthFraction: widthFraction ?? p.widthFraction,
      heightFraction: p.heightFraction,
      rotationDegrees: p.rotationDegrees,
      opacity: opacity ?? p.opacity,
      cornerRadiusFraction: cornerRadiusFraction ?? p.cornerRadiusFraction,
      flipHorizontal: p.flipHorizontal,
      flipVertical: p.flipVertical,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('PiP placement', style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            ChoiceChip(
              key: const Key('fx-pip-none'),
              label: const Text('fit centre'),
              selected: pip == null,
              onSelected: (_) => _commit(fx.copyWith(clearPip: true)),
            ),
            for (final corner in colour.PipCorner.values)
              ChoiceChip(
                key: Key('fx-pip-${corner.name}'),
                label: Text(corner.name),
                selected:
                    pip != null &&
                    pip ==
                        colour.PipTransform.inCorner(
                          corner,
                          widthFraction: pip.widthFraction,
                          heightFraction: pip.heightFraction,
                          opacity: pip.opacity,
                          cornerRadiusFraction: pip.cornerRadiusFraction,
                        ),
                onSelected: (_) => _commit(
                  fx.copyWith(
                    pip: colour.PipTransform.inCorner(
                      corner,
                      widthFraction: pip?.widthFraction ?? 0.35,
                      heightFraction:
                          pip?.heightFraction ??
                          heightFor(pip?.widthFraction ?? 0.35),
                      opacity: pip?.opacity ?? 1,
                      cornerRadiusFraction: pip?.cornerRadiusFraction ?? 0.06,
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (pip != null) ...[
          _FxSlider(
            sliderKey: const Key('fx-pip-width'),
            label: 'PiP width',
            value: pip.widthFraction,
            min: 0.1,
            max: 1,
            divisions: 36,
            format: (v) => '${(v * 100).toStringAsFixed(0)}%',
            onCommit: (v) =>
                _commit(fx.copyWith(pip: rebuild(pip, widthFraction: v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-pip-opacity'),
            label: 'PiP opacity',
            value: pip.opacity,
            min: 0,
            max: 1,
            divisions: 20,
            onCommit: (v) =>
                _commit(fx.copyWith(pip: rebuild(pip, opacity: v))),
          ),
          _FxSlider(
            sliderKey: const Key('fx-pip-corner'),
            label: 'Corner radius',
            value: pip.cornerRadiusFraction,
            min: 0,
            max: 0.5,
            divisions: 25,
            onCommit: (v) => _commit(
              fx.copyWith(pip: rebuild(pip, cornerRadiusFraction: v)),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stabilizeControls(ClipTrackEffects fx) {
    final label = stabilizePresetLabel(fx.stabilize);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Stabilization', style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            ChoiceChip(
              key: const Key('fx-stabilize-off'),
              label: const Text('off'),
              selected: fx.stabilize == null,
              onSelected: (_) => _commit(fx.copyWith(clearStabilize: true)),
            ),
            for (final entry in stabilizePresets.entries)
              ChoiceChip(
                key: Key('fx-stabilize-${entry.key}'),
                label: Text(entry.key),
                selected: label == entry.key,
                onSelected: (_) => _commit(fx.copyWith(stabilize: entry.value)),
              ),
          ],
        ),
        const _FxNote(
          'FFmpeg deshake (single-pass, translation only): strong '
          'or rotational shake is only partly removed and edges '
          'can smear. Two-pass stabilization needs a motion '
          'estimator that is not bundled yet.',
        ),
      ],
    );
  }

  Widget _opticalControls(core.Clip clip, ClipTrackEffects fx) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('fx-optical-toggle'),
          dense: true,
          title: const Text('Optical-flow slow motion'),
          subtitle: Text(
            clip.speed < 1
                ? 'Export synthesizes in-between frames '
                      '(minterpolate) instead of duplicating them. '
                      'Synthesized frames can warp on fast motion; '
                      'render is slow.'
                : 'Only applies when the clip is slowed below 1x '
                      '(Edit > Speed). This clip is ${clip.speed}x.',
            style: TcType.caption,
          ),
          value: fx.opticalFlow,
          onChanged: (v) => _commit(fx.copyWith(opticalFlow: v)),
        ),
      ],
    );
  }
}

class _TrackingNote extends StatelessWidget {
  const _TrackingNote();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.only(top: TcSpacing.md, bottom: TcSpacing.sm),
    child: Text(
      'Motion tracking: NOT RUN — no tracker engine is bundled '
      'yet, so nothing here fakes attachment. Keyframe position/'
      'scale manually in Edit; that is the honest substitute '
      'until a tracker lands.',
      key: Key('fx-tracking-not-run'),
      style: TcType.caption,
    ),
  );
}
