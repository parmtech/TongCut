import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_l10n/tongcut_l10n.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_text/tongcut_text.dart' as text;

import '../design/tokens.dart';
import '../home/library_packs.dart'
    show
        loadLibraryAnimatedStickers,
        loadLibraryMusic,
        loadLibraryShapeStickerIds,
        loadLibrarySfx,
        loadLibraryTextStyles,
        loadLibraryWordStickers;
import '../home/template_catalog.dart' show kStarterStickerIds;
import '../l10n/app_locale.dart';
import '../timeline/timeline_widget.dart' show formatTimelineTime;
import '../preview/preview_audio.dart'
    show PreviewAudioPlayer, defaultPreviewAudioPlayer;
import 'animated_sticker.dart';
import 'audio_depth2.dart';
import 'audio_fx.dart';
import 'music_library.dart';
import 'sfx_library.dart';
import 'editor_controller.dart';
import 'layer_anim_effects_sheet.dart';
import 'caption_io.dart' show captionStyleProperties;
import 'text_animation.dart';
import 'text_decoration.dart';
import 'svg_sticker.dart';
import 'track_effects_sheet.dart';

/// L1 editor tool sheets: Audio, Text, Stickers, Effects, Captions.
///
/// Every control writes real timeline/project state through
/// [EditorController] (one undoable command per commit) using the
/// clip property conventions the export planner reads, so preview
/// layers and export agree. Honest limits are labelled in the
/// sheets themselves: preview audio is a rendered mix (M1, see
/// docs/PREVIEW_AUDIO.md), range
/// effects are applied in export (preview lists the layer), and
/// captions are manual only (auto captions are AI, skipped).
/// Stickers are TongCut's own word/symbol catalogue drawn with the
/// bundled OFL fonts — no external sticker assets.

void showAudioSheet(
  BuildContext context,
  EditorController controller, {
  Future<List<BundledMusicTrack>> Function()? musicLoader,
  PreviewAudioPlayer? musicPlayer,
  Future<InstalledMusic> Function(BundledMusicTrack track)? musicInstaller,
  Future<List<BundledSfx>> Function()? sfxLoader,
  Future<InstalledSfx> Function(BundledSfx sfx)? sfxInstaller,
}) => _showSheet(
  context,
  _AudioSheet(
    controller: controller,
    musicLoader: musicLoader,
    musicPlayer: musicPlayer,
    musicInstaller: musicInstaller,
    sfxLoader: sfxLoader,
    sfxInstaller: sfxInstaller,
  ),
);

void showTextSheet(BuildContext context, EditorController controller) =>
    _showSheet(context, _TextSheet(controller: controller));

void showStickersSheet(BuildContext context, EditorController controller) =>
    _showSheet(context, _StickersSheet(controller: controller));

void showEffectsSheet(BuildContext context, EditorController controller) =>
    _showSheet(context, _EffectsSheet(controller: controller));

void showCaptionsSheet(BuildContext context, EditorController controller) =>
    _showSheet(context, _CaptionsSheet(controller: controller));

void _showSheet(BuildContext context, Widget sheet) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) =>
        FractionallySizedBox(heightFactor: 0.88, child: sheet),
  );
}

/// Own sticker catalogue: words/symbols whose glyphs exist in the
/// bundled OFL fonts (verified against the TTF cmaps), so export
/// drawtext never renders tofu. [fontId] names the bundled font
/// that carries the glyphs.
class StickerChoice {
  const StickerChoice(this.id, this.content, this.fontId);
  final String id;
  final String content;
  final String fontId;
}

const stickerCatalogue = <StickerChoice>[
  StickerChoice('wow', 'WOW!', 'bebas-neue'),
  StickerChoice('new', 'NEW', 'bebas-neue'),
  StickerChoice('live', 'LIVE', 'bebas-neue'),
  StickerChoice('sale', 'SALE', 'bebas-neue'),
  StickerChoice('top', 'TOP', 'bebas-neue'),
  StickerChoice('yes', 'YES!', 'bebas-neue'),
  StickerChoice('omg', 'OMG', 'bebas-neue'),
  StickerChoice('go', 'GO!', 'bebas-neue'),
  StickerChoice('diamond', '◊', 'bebas-neue'),
  StickerChoice('circle', '○', 'bebas-neue'),
  StickerChoice('triangle', '∆', 'bebas-neue'),
  StickerChoice('burst', '※', 'noto-sans'),
  StickerChoice('bang', '‼', 'noto-sans'),
];

/// Flutter font family for a bundled font id (pack word stickers /
/// text styles), so chips render in the font export will burn.
String packFontFamily(String fontId) => switch (fontId) {
  'bebas-neue' => 'Bebas Neue',
  'noto-sans-gurmukhi' => 'Noto Sans Gurmukhi',
  'noto-sans-devanagari' => 'Noto Sans Devanagari',
  _ => 'Noto Sans',
};

const _colorChoices = <String, int>{
  'white': 0xFFFFFFFF,
  'lemon': 0xFFE8E277,
  'black': 0xFF000000,
  'red': 0xFFE53935,
  'blue': 0xFF1E88E5,
  'green': 0xFF43A047,
};

abstract class _SheetState<T extends StatefulWidget> extends State<T> {
  EditorController get controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_rebuild);
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller.removeListener(_rebuild);
    super.dispose();
  }
}

class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({
    required this.sheetKey,
    required this.title,
    required this.children,
  });

  final Key sheetKey;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        key: sheetKey,
        padding: const EdgeInsets.all(TcSpacing.md),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(context.tKnown(title), style: TcType.headline),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: context.t('Close'),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: TcSpacing.sm),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: TcSpacing.sm),
    child: Text(context.tStrict(text), style: TcType.caption),
  );
}

class _ColorRow extends StatelessWidget {
  const _ColorRow({
    required this.keyPrefix,
    required this.selectedArgb,
    required this.onSelected,
  });

  final String keyPrefix;
  final int selectedArgb;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: TcSpacing.xs,
      children: [
        for (final entry in _colorChoices.entries)
          ChoiceChip(
            key: Key('$keyPrefix-color-${entry.key}'),
            avatar: CircleAvatar(
              radius: 8,
              backgroundColor: Color(entry.value),
            ),
            label: Text(context.tKnown(entry.key)),
            selected: selectedArgb == entry.value,
            onSelected: (_) => onSelected(entry.value),
          ),
      ],
    );
  }
}

/// Per-property stroke / shadow / glow / background controls
/// (slice 6), shared by the Text sheet and the per-cue caption
/// style section. Each property is independent: enable, colour,
/// opacity (the colour's alpha), and size/offset/padding as a
/// fraction of canvas height — the same [TextDecoration] preview
/// draws and export burns in.
class _DecorationControls extends StatelessWidget {
  const _DecorationControls({
    required this.keyPrefix,
    required this.value,
    required this.onChanged,
  });

  final String keyPrefix;
  final TextDecoration value;
  final ValueChanged<TextDecoration> onChanged;

  Widget _color(String name, int argb, ValueChanged<int> onArgb) => _ColorRow(
    keyPrefix: '$keyPrefix-$name',
    // Chips compare opaque colours; opacity is its own slider
    // and selecting a colour preserves the current alpha.
    selectedArgb: argb | 0xFF000000,
    onSelected: (rgb) => onArgb((argb & 0xFF000000) | (rgb & 0xFFFFFF)),
  );

  Widget _opacity(
    BuildContext context,
    String name,
    int argb,
    ValueChanged<int> onArgb,
  ) {
    final opacity = ((argb >> 24) & 0xFF) / 255;
    return Row(
      children: [
        Text(
          context.t('{0} opacity {1}%', [name, (opacity * 100).round()]),
          style: TcType.label,
        ),
        Expanded(
          child: Slider(
            key: Key('$keyPrefix-$name-opacity'),
            value: opacity.clamp(0.05, 1.0).toDouble(),
            min: 0.05,
            max: 1,
            divisions: 19,
            onChanged: (v) =>
                onArgb(((v * 255).round() << 24) | (argb & 0xFFFFFF)),
          ),
        ),
      ],
    );
  }

  Widget _fraction(
    String key,
    String label,
    double fraction,
    double min,
    double max,
    ValueChanged<double> onValue,
  ) => Row(
    children: [
      Text(
        '$label ${(fraction * 100).toStringAsFixed(1)}%',
        style: TcType.label,
      ),
      Expanded(
        child: Slider(
          key: Key('$keyPrefix-$key'),
          value: fraction.clamp(min, max).toDouble(),
          min: min,
          max: max,
          divisions: 40,
          onChanged: onValue,
        ),
      ),
    ],
  );

  Widget _section(
    BuildContext context,
    String name,
    String title,
    bool enabled,
    ValueChanged<bool> onEnabled,
    List<Widget> children,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SwitchListTile(
        key: Key('$keyPrefix-$name-enabled'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(context.tKnown(title)),
        value: enabled,
        onChanged: onEnabled,
      ),
      if (enabled) ...children,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final v = value;
    return Column(
      key: Key('$keyPrefix-decoration'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section(
          context,
          'stroke',
          'Stroke (outline)',
          v.strokeEnabled,
          (e) => onChanged(v.copyWith(strokeEnabled: e)),
          [
            _color(
              'stroke',
              v.strokeColorArgb,
              (c) => onChanged(v.copyWith(strokeColorArgb: c)),
            ),
            _fraction(
              'stroke-width',
              'Stroke width',
              v.strokeWidthFraction,
              0,
              TextDecoration.maxStrokeWidthFraction,
              (w) => onChanged(v.copyWith(strokeWidthFraction: w)),
            ),
            _opacity(
              context,
              'stroke',
              v.strokeColorArgb,
              (c) => onChanged(v.copyWith(strokeColorArgb: c)),
            ),
          ],
        ),
        _section(
          context,
          'shadow',
          'Shadow',
          v.shadowEnabled,
          (e) => onChanged(v.copyWith(shadowEnabled: e)),
          [
            _color(
              'shadow',
              v.shadowColorArgb,
              (c) => onChanged(v.copyWith(shadowColorArgb: c)),
            ),
            _fraction(
              'shadow-x',
              'Shadow X',
              v.shadowXFraction,
              -TextDecoration.maxShadowOffsetFraction,
              TextDecoration.maxShadowOffsetFraction,
              (x) => onChanged(v.copyWith(shadowXFraction: x)),
            ),
            _fraction(
              'shadow-y',
              'Shadow Y',
              v.shadowYFraction,
              -TextDecoration.maxShadowOffsetFraction,
              TextDecoration.maxShadowOffsetFraction,
              (y) => onChanged(v.copyWith(shadowYFraction: y)),
            ),
            _opacity(
              context,
              'shadow',
              v.shadowColorArgb,
              (c) => onChanged(v.copyWith(shadowColorArgb: c)),
            ),
          ],
        ),
        _section(
          context,
          'glow',
          'Glow',
          v.glowEnabled,
          (e) => onChanged(v.copyWith(glowEnabled: e)),
          [
            _color(
              'glow',
              v.glowColorArgb,
              (c) => onChanged(v.copyWith(glowColorArgb: c)),
            ),
            _fraction(
              'glow-radius',
              'Glow radius',
              v.glowRadiusFraction,
              0,
              TextDecoration.maxGlowRadiusFraction,
              (r) => onChanged(v.copyWith(glowRadiusFraction: r)),
            ),
            _opacity(
              context,
              'glow',
              v.glowColorArgb,
              (c) => onChanged(v.copyWith(glowColorArgb: c)),
            ),
          ],
        ),
        _section(
          context,
          'background',
          'Background box',
          v.backgroundEnabled,
          (e) => onChanged(v.copyWith(backgroundEnabled: e)),
          [
            _color(
              'background',
              v.backgroundColorArgb,
              (c) => onChanged(v.copyWith(backgroundColorArgb: c)),
            ),
            _fraction(
              'background-padding',
              'Box padding',
              v.backgroundPaddingFraction ?? 0.0074,
              0,
              TextDecoration.maxBackgroundPaddingFraction,
              (pad) => onChanged(v.copyWith(backgroundPaddingFraction: pad)),
            ),
            _opacity(
              context,
              'background',
              v.backgroundColorArgb,
              (c) => onChanged(v.copyWith(backgroundColorArgb: c)),
            ),
          ],
        ),
      ],
    );
  }
}

class _DurationRow extends StatelessWidget {
  const _DurationRow({
    required this.keyPrefix,
    required this.seconds,
    required this.onSelected,
  });

  final String keyPrefix;
  final int seconds;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: TcSpacing.xs,
      children: [
        for (final s in const [2, 3, 5])
          ChoiceChip(
            key: Key('$keyPrefix-duration-$s'),
            label: Text(context.t('{0}s', [s])),
            selected: seconds == s,
            onSelected: (_) => onSelected(s),
          ),
      ],
    );
  }
}

class _ClipList extends StatelessWidget {
  const _ClipList({
    required this.keyPrefix,
    required this.clips,
    required this.controller,
    required this.emptyText,
  });

  final String keyPrefix;
  final List<core.Clip> clips;
  final EditorController controller;
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    if (clips.isEmpty) return _Note(emptyText);
    return Column(
      children: [
        for (final clip in clips)
          ListTile(
            dense: true,
            selected: controller.selectedClipId == clip.id,
            title: Text(
              clip.text ?? clip.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${formatTimelineTime(clip.start)} – '
              '${formatTimelineTime(clip.end)}',
              style: TcType.caption,
            ),
            onTap: () => controller.selectClip(clip.id),
            trailing: IconButton(
              key: Key('$keyPrefix-delete-${clip.id}'),
              icon: const Icon(Icons.delete_outline),
              tooltip: context.t('Delete clip'),
              onPressed: () => controller.deleteClip(clip.id),
            ),
          ),
      ],
    );
  }
}

double _propNum(core.Clip? clip, String key, double fallback) {
  final value = clip?.properties[key];
  return value is num ? value.toDouble() : fallback;
}

// --- Audio ------------------------------------------------------------

class _AudioSheet extends StatefulWidget {
  const _AudioSheet({
    required this.controller,
    this.musicLoader,
    this.musicPlayer,
    this.musicInstaller,
    this.sfxLoader,
    this.sfxInstaller,
  });
  final EditorController controller;

  /// Injectable for tests; defaults to the bundled own pack.
  final Future<List<BundledMusicTrack>> Function()? musicLoader;
  final PreviewAudioPlayer? musicPlayer;
  final Future<InstalledMusic> Function(BundledMusicTrack track)?
  musicInstaller;

  /// Injectable for tests; defaults to the bundled own pack.
  final Future<List<BundledSfx>> Function()? sfxLoader;
  final Future<InstalledSfx> Function(BundledSfx sfx)? sfxInstaller;

  @override
  State<_AudioSheet> createState() => _AudioSheetState();
}

class _AudioSheetState extends _SheetState<_AudioSheet> {
  @override
  EditorController get controller => widget.controller;

  double? _volumeDraft;
  double? _fadeInDraft;
  double? _fadeOutDraft;
  double? _eqLowDraft;
  double? _eqMidDraft;
  double? _eqHighDraft;
  double? _noiseDraft;
  double? _duckDraft;

  late final Future<List<BundledMusicTrack>> _musicFuture =
      (widget.musicLoader ?? loadLibraryMusic)();
  late final PreviewAudioPlayer _musicPlayer =
      widget.musicPlayer ?? defaultPreviewAudioPlayer();
  String? _previewingMusicId;
  String? _musicError;
  bool _musicBusy = false;
  late final Future<List<BundledSfx>> _sfxFuture =
      (widget.sfxLoader ?? loadLibrarySfx)();
  String? _previewingSfxId;
  String? _sfxError;
  bool _sfxBusy = false;
  String _sfxCategory = 'all';
  bool _loopMusicToEnd = true;
  bool _beatTrimMusic = false;
  double? _bpmDraft;
  late final TextEditingController _extractPath = TextEditingController(
    text:
        '${Platform.environment['HOME'] ?? Directory.systemTemp.path}'
        '/tongcut-extracted-audio.wav',
  );

  Future<InstalledMusic> _installMusic(BundledMusicTrack track) async {
    final installer = widget.musicInstaller;
    if (installer != null) return installer(track);
    return installBundledMusic(
      track,
      musicDirectory: await resolveMusicDirectory(),
    );
  }

  Future<void> _toggleMusicPreview(BundledMusicTrack track) async {
    if (_previewingMusicId == track.id) {
      await _musicPlayer.stop();
      if (mounted) setState(() => _previewingMusicId = null);
      return;
    }
    setState(() {
      _musicBusy = true;
      _musicError = null;
    });
    try {
      final installed = await _installMusic(track);
      await _musicPlayer.stop();
      await _musicPlayer.play(installed.path);
      if (mounted) setState(() => _previewingMusicId = track.id);
    } catch (e) {
      if (mounted) {
        setState(() {
          _previewingMusicId = null;
          _musicError = 'Music preview failed: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _musicBusy = false);
    }
  }

  Future<void> _addMusic(BundledMusicTrack track) async {
    setState(() {
      _musicBusy = true;
      _musicError = null;
    });
    try {
      final installed = await _installMusic(track);
      await _musicPlayer.stop();
      if (!mounted) return;
      setState(() => _previewingMusicId = null);
      controller.addBundledMusic(
        track,
        installed.path,
        loopToTimelineEnd: _loopMusicToEnd,
        beatTrim: _beatTrimMusic,
      );
    } catch (e) {
      if (mounted) setState(() => _musicError = 'Could not add music: $e');
    } finally {
      if (mounted) setState(() => _musicBusy = false);
    }
  }

  Future<InstalledSfx> _installSfx(BundledSfx sfx) async {
    final installer = widget.sfxInstaller;
    if (installer != null) return installer(sfx);
    return installBundledSfx(sfx, sfxDirectory: await resolveSfxDirectory());
  }

  Future<void> _toggleSfxPreview(BundledSfx sfx) async {
    if (_previewingSfxId == sfx.id) {
      await _musicPlayer.stop();
      if (mounted) setState(() => _previewingSfxId = null);
      return;
    }
    setState(() {
      _sfxBusy = true;
      _sfxError = null;
    });
    try {
      final installed = await _installSfx(sfx);
      await _musicPlayer.stop();
      await _musicPlayer.play(installed.path);
      if (mounted) {
        setState(() {
          _previewingSfxId = sfx.id;
          _previewingMusicId = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _previewingSfxId = null;
          _sfxError = 'Sound effect preview failed: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _sfxBusy = false);
    }
  }

  Future<void> _addSfx(BundledSfx sfx) async {
    setState(() {
      _sfxBusy = true;
      _sfxError = null;
    });
    try {
      final installed = await _installSfx(sfx);
      await _musicPlayer.stop();
      if (!mounted) return;
      setState(() => _previewingSfxId = null);
      controller.addBundledSfx(sfx, installed.path);
    } catch (e) {
      if (mounted) {
        setState(() => _sfxError = 'Could not add sound effect: $e');
      }
    } finally {
      if (mounted) setState(() => _sfxBusy = false);
    }
  }

  @override
  void dispose() {
    _extractPath.dispose();
    _musicPlayer.stop();
    super.dispose();
  }

  Widget _slider({
    required String keyName,
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onDraft,
    required ValueChanged<double> onCommit,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.tKnown(label), style: TcType.label),
        Slider(
          key: Key(keyName),
          semanticFormatterCallback: (v) =>
              '${context.tKnown(label)} ${v.toStringAsFixed(2)}',
          value: value.clamp(min, max).toDouble(),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: (v) => setState(() => onDraft(v)),
          onChangeEnd: onCommit,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final track = clip == null ? null : controller.trackOfClip(clip.id);
    final audioAssets = [
      for (final asset in controller.mediaBin)
        if (asset.kind == media.MediaKind.audio) asset,
    ];
    final volume =
        _volumeDraft ?? (clip?.baseValues[core.KeyframeProperty.volume] ?? 1.0);
    final fadeIn = _fadeInDraft ?? _propNum(clip, 'fadeInMs', 0);
    final fadeOut = _fadeOutDraft ?? _propNum(clip, 'fadeOutMs', 0);
    // Fades can run the whole clip (capped at 10s in the UI).
    final fadeMax = clip == null
        ? 2000.0
        : clip.duration.inMilliseconds.clamp(2000, 10000).toDouble();
    final eq = clip == null ? (low: 0.0, mid: 0.0, high: 0.0) : eqGainsOf(clip);
    final noise = _noiseDraft ?? (clip == null ? 0.0 : noiseReductionOf(clip));
    final duck =
        _duckDraft ?? (clip == null ? 0.0 : _propNum(clip, 'duckAmountDb', 0));
    final role = clip?.properties['audioRole'];
    final voiceFx = clip?.properties['voiceFx'];
    final recording = controller.recordingVoiceover;
    return _SheetScaffold(
      sheetKey: const Key('audio-sheet'),
      title: context.t('Audio'),
      children: [
        const _Note(
          'Volume, fades, EQ, noise reduction, voice effects and '
          'ducking apply in the export mix and in preview audio '
          'playback (rendered mix synced to the playhead) — same '
          'filters both ways.',
        ),
        Text(context.t('Own music library'), style: TcType.title),
        const _Note(
          'TongCut\'s own generated loops (MIT, licence record in '
          'the asset pack) — no third-party music. Preview a loop, '
          'then add it at the playhead as a music clip.',
        ),
        SwitchListTile(
          key: const Key('music-loop-toggle'),
          dense: true,
          title: Text(context.t('Loop to end of timeline')),
          subtitle: Text(
            context.t(
              'Repeat the loop back to back until the timeline ends (last repeat trimmed to fit).',
            ),
          ),
          value: _loopMusicToEnd,
          onChanged: (v) => setState(() => _loopMusicToEnd = v),
        ),
        SwitchListTile(
          key: const Key('music-beat-trim-toggle'),
          dense: true,
          title: Text(context.t('Trim to beat grid')),
          subtitle: Text(
            context.t(
              'Snap the music end to whole beats at the track BPM (grid from the clip start; or detect beats below).',
            ),
          ),
          value: _beatTrimMusic,
          onChanged: (v) => setState(() => _beatTrimMusic = v),
        ),
        FutureBuilder<List<BundledMusicTrack>>(
          future: _musicFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const _Note('Loading bundled music…');
            }
            if (snapshot.hasError) {
              return _Note('Bundled music failed to load: ${snapshot.error}');
            }
            final tracks = snapshot.data ?? const <BundledMusicTrack>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final track in tracks)
                  ListTile(
                    key: Key('music-track-${track.id}'),
                    dense: true,
                    leading: const Icon(Icons.library_music_outlined),
                    title: Text(context.tKnown(track.name)),
                    subtitle: Text(
                      context.t('{0} BPM · {1}s loop · {2} · {3}', [
                        track.bpm,
                        track.seconds.toStringAsFixed(0),
                        track.mood.isEmpty
                            ? track.licence
                            : '${context.tKnown(track.mood)} · '
                                  '${track.licence}',
                        track.creator,
                      ]),
                    ),
                    trailing: Wrap(
                      spacing: TcSpacing.xs,
                      children: [
                        IconButton(
                          key: Key('music-preview-${track.id}'),
                          tooltip: _previewingMusicId == track.id
                              ? 'Stop preview'
                              : 'Preview ${track.name}',
                          onPressed: _musicBusy
                              ? null
                              : () => _toggleMusicPreview(track),
                          icon: Icon(
                            _previewingMusicId == track.id
                                ? Icons.stop_circle_outlined
                                : Icons.play_circle_outline,
                          ),
                        ),
                        FilledButton(
                          key: Key('music-add-${track.id}'),
                          onPressed: _musicBusy ? null : () => _addMusic(track),
                          child: Text(context.t('Add')),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        if (_musicError != null) _Note(_musicError!),
        const Divider(),
        Text(context.t('Own sound effects'), style: TcType.title),
        const _Note(
          'TongCut\'s own synthesised effects (MIT, licence record '
          'per effect in the asset pack) — no third-party samples. '
          'Preview an effect, then add it at the playhead.',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final category in ['all', ...sfxCategories])
              ChoiceChip(
                key: Key('sfx-category-$category'),
                label: Text(context.tKnown(category)),
                selected: _sfxCategory == category,
                onSelected: (_) => setState(() => _sfxCategory = category),
              ),
          ],
        ),
        FutureBuilder<List<BundledSfx>>(
          future: _sfxFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const _Note('Loading bundled sound effects…');
            }
            if (snapshot.hasError) {
              return _Note(
                'Bundled sound effects failed to load: ${snapshot.error}',
              );
            }
            final effects = [
              for (final e in snapshot.data ?? const <BundledSfx>[])
                if (_sfxCategory == 'all' || e.category == _sfxCategory) e,
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final sfx in effects)
                  ListTile(
                    key: Key('sfx-effect-${sfx.id}'),
                    dense: true,
                    leading: const Icon(Icons.graphic_eq_outlined),
                    title: Text(context.tKnown(sfx.name)),
                    subtitle: Text(
                      context.t('{0} · {1}s · {2} · {3}', [
                        sfx.category,
                        sfx.seconds.toStringAsFixed(2),
                        sfx.licence,
                        sfx.creator,
                      ]),
                    ),
                    trailing: Wrap(
                      spacing: TcSpacing.xs,
                      children: [
                        IconButton(
                          key: Key('sfx-preview-${sfx.id}'),
                          tooltip: _previewingSfxId == sfx.id
                              ? 'Stop preview'
                              : 'Preview ${sfx.name}',
                          onPressed: _sfxBusy
                              ? null
                              : () => _toggleSfxPreview(sfx),
                          icon: Icon(
                            _previewingSfxId == sfx.id
                                ? Icons.stop_circle_outlined
                                : Icons.play_circle_outline,
                          ),
                        ),
                        FilledButton(
                          key: Key('sfx-add-${sfx.id}'),
                          onPressed: _sfxBusy ? null : () => _addSfx(sfx),
                          child: Text(context.t('Add')),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        if (_sfxError != null) _Note(_sfxError!),
        const Divider(),
        Text(context.t('Beat markers'), style: TcType.title),
        _Note(
          controller.beatMarkers.isEmpty
              ? 'No beat markers yet. Tap Add beat at the playhead '
                    'while listening, or select a music clip and '
                    'detect beats (classic DSP onset + tempo '
                    'analysis, no AI).'
              : '${controller.beatMarkers.length} beat markers on '
                    'the timeline. Snap moves the playhead to the '
                    'nearest beat; detected tempo is recorded on '
                    'the clip for beat-grid trim.',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            FilledButton.icon(
              key: const Key('audio-beat-add'),
              onPressed: controller.addBeatMarkerAtPlayhead,
              icon: const Icon(Icons.music_note_outlined, size: 18),
              label: Text(context.t('Add beat at playhead')),
            ),
            FilledButton.icon(
              key: const Key('audio-beat-detect'),
              onPressed: controller.detectingBeats
                  ? null
                  : () => controller.detectBeatsOnSelectedClip(),
              icon: const Icon(Icons.graphic_eq_outlined, size: 18),
              label: Text(
                controller.detectingBeats
                    ? 'Detecting…'
                    : 'Detect beats on selected clip',
              ),
            ),
            OutlinedButton.icon(
              key: const Key('audio-beat-snap'),
              onPressed: controller.snapPlayheadToBeat,
              icon: const Icon(Icons.my_location_outlined, size: 18),
              label: Text(context.t('Snap to nearest beat')),
            ),
            OutlinedButton.icon(
              key: const Key('audio-beat-clear'),
              onPressed: controller.clearBeatMarkers,
              icon: const Icon(Icons.clear_all_outlined, size: 18),
              label: Text(context.t('Clear beat markers')),
            ),
          ],
        ),
        const Divider(),
        Text(context.t('Voiceover'), style: TcType.title),
        _Note(
          controller.voiceRecorder.isSupported
              ? 'Record with the ${controller.voiceRecorder.label}; '
                    'the take lands at the playhead as a voice clip. '
                    'Microphone permission is asked only when you '
                    'tap Record.'
              : 'Voiceover recording is ${controller.voiceRecorder.label}. '
                    'Import a voice file and add it from the media '
                    'bin instead.',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            if (!recording)
              FilledButton.icon(
                key: const Key('audio-voiceover-record'),
                onPressed: () => controller.startVoiceover(),
                icon: const Icon(Icons.mic_outlined),
                label: Text(context.t('Record voiceover')),
              )
            else ...[
              FilledButton.icon(
                key: const Key('audio-voiceover-stop'),
                onPressed: () => controller.stopVoiceover(),
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(context.t('Stop & place at playhead')),
              ),
              TextButton(
                key: const Key('audio-voiceover-cancel'),
                onPressed: () => controller.cancelVoiceover(),
                child: Text(context.t('Discard')),
              ),
            ],
          ],
        ),
        if (recording)
          const _Note('Recording… speak now, then Stop to place the take.'),
        const Divider(),
        Text(context.t('Add audio from media bin'), style: TcType.title),
        if (audioAssets.isEmpty)
          _Note(
            'No audio files in the media bin yet. Import an audio '
            'file with the Import button, then add it here. A video '
            "clip's own audio is adjusted below when it is selected.",
          )
        else
          for (final asset in audioAssets)
            ListTile(
              dense: true,
              leading: const Icon(Icons.audiotrack_outlined),
              title: Text(context.tKnown(asset.displayName)),
              trailing: FilledButton(
                key: Key('audio-add-${asset.id}'),
                onPressed: () => controller.addBinAssetToTimeline(asset.id),
                child: Text(context.t('Add')),
              ),
            ),
        const Divider(),
        if (clip == null)
          const _Note(
            'Select a clip on the timeline to set its volume, '
            'fades, EQ, noise reduction, voice effect and ducking.',
          )
        else ...[
          Text(context.t('Selected: {0}', [clip.label]), style: TcType.title),
          _slider(
            keyName: 'audio-volume',
            label: context.t('Volume {0}x', [volume.toStringAsFixed(2)]),
            value: volume,
            min: 0,
            max: 2,
            divisions: 40,
            onDraft: (v) => _volumeDraft = v,
            onCommit: (v) {
              _volumeDraft = null;
              controller.setSelectedVolume(v);
            },
          ),
          _slider(
            keyName: 'audio-fade-in',
            label: context.t('Fade in {0} ms', [fadeIn.round()]),
            value: fadeIn,
            min: 0,
            max: fadeMax,
            divisions: 50,
            onDraft: (v) => _fadeInDraft = v,
            onCommit: (v) {
              _fadeInDraft = null;
              controller.setSelectedAudioFades(fadeInMs: v.round());
            },
          ),
          _slider(
            keyName: 'audio-fade-out',
            label: context.t('Fade out {0} ms', [fadeOut.round()]),
            value: fadeOut,
            min: 0,
            max: fadeMax,
            divisions: 50,
            onDraft: (v) => _fadeOutDraft = v,
            onCommit: (v) {
              _fadeOutDraft = null;
              controller.setSelectedAudioFades(fadeOutMs: v.round());
            },
          ),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              ChoiceChip(
                key: const Key('audio-fade-curve-tri'),
                label: Text(context.t('Linear fades')),
                selected: fadeCurveOf(clip) == 'tri',
                onSelected: (_) => controller.setSelectedFadeCurve('tri'),
              ),
              ChoiceChip(
                key: const Key('audio-fade-curve-qsin'),
                label: Text(context.t('Smooth fades')),
                selected: fadeCurveOf(clip) == 'qsin',
                onSelected: (_) => controller.setSelectedFadeCurve('qsin'),
              ),
              ActionChip(
                key: const Key('audio-crossfade-next'),
                avatar: const Icon(Icons.swap_horiz, size: 18),
                label: Text(context.t('Crossfade into next clip (1s)')),
                onPressed: () => controller.crossfadeSelectedWithNext(),
              ),
            ],
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(context.t('Equalizer'), style: TcType.title),
          _slider(
            keyName: 'audio-eq-low',
            label: context.t('Bass 100Hz {0} dB', [
              (_eqLowDraft ?? eq.low).toStringAsFixed(0),
            ]),
            value: _eqLowDraft ?? eq.low,
            min: -12,
            max: 12,
            divisions: 24,
            onDraft: (v) => _eqLowDraft = v,
            onCommit: (v) {
              _eqLowDraft = null;
              controller.setSelectedEq(lowDb: v);
            },
          ),
          _slider(
            keyName: 'audio-eq-mid',
            label: context.t('Mid 1kHz {0} dB', [
              (_eqMidDraft ?? eq.mid).toStringAsFixed(0),
            ]),
            value: _eqMidDraft ?? eq.mid,
            min: -12,
            max: 12,
            divisions: 24,
            onDraft: (v) => _eqMidDraft = v,
            onCommit: (v) {
              _eqMidDraft = null;
              controller.setSelectedEq(midDb: v);
            },
          ),
          _slider(
            keyName: 'audio-eq-high',
            label: context.t('Treble 8kHz {0} dB', [
              (_eqHighDraft ?? eq.high).toStringAsFixed(0),
            ]),
            value: _eqHighDraft ?? eq.high,
            min: -12,
            max: 12,
            divisions: 24,
            onDraft: (v) => _eqHighDraft = v,
            onCommit: (v) {
              _eqHighDraft = null;
              controller.setSelectedEq(highDb: v);
            },
          ),
          _slider(
            keyName: 'audio-noise-reduction',
            label: context.t('Noise reduction {0}%', [(noise * 100).round()]),
            value: noise,
            min: 0,
            max: 1,
            divisions: 20,
            onDraft: (v) => _noiseDraft = v,
            onCommit: (v) {
              _noiseDraft = null;
              controller.setSelectedNoiseReduction(v);
            },
          ),
          Text(context.t('Voice effect'), style: TcType.title),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              ChoiceChip(
                key: const Key('audio-voice-fx-none'),
                label: Text(context.t('None')),
                selected: voiceFx == null,
                onSelected: (_) => controller.setSelectedVoiceFx(null),
              ),
              for (final preset in voiceFxPresets)
                ChoiceChip(
                  key: Key('audio-voice-fx-${preset.id}'),
                  label: Text(context.tKnown(preset.label)),
                  selected: voiceFx == preset.id,
                  onSelected: (_) => controller.setSelectedVoiceFx(preset.id),
                ),
            ],
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(context.t('Ducking'), style: TcType.title),
          const _Note(
            'Mark the talking clip as Voice, then set ducking on '
            'the music: it dips automatically while voice/other '
            'audio plays (sidechain), in preview and export.',
          ),
          Wrap(
            spacing: TcSpacing.xs,
            children: [
              ChoiceChip(
                key: const Key('audio-role-none'),
                label: Text(context.t('No role')),
                selected: role == null,
                onSelected: (_) => controller.setSelectedAudioRole(null),
              ),
              ChoiceChip(
                key: const Key('audio-role-voice'),
                label: Text(context.t('Voice')),
                selected: role == 'voice',
                onSelected: (_) => controller.setSelectedAudioRole('voice'),
              ),
              ChoiceChip(
                key: const Key('audio-role-music'),
                label: Text(context.t('Music')),
                selected: role == 'music',
                onSelected: (_) => controller.setSelectedAudioRole('music'),
              ),
            ],
          ),
          _slider(
            keyName: 'audio-ducking',
            label: role == 'voice'
                ? 'Ducking off for voice clips'
                : 'Duck under voice ${duck.toStringAsFixed(0)} dB',
            value: role == 'voice' ? 0 : duck,
            min: 0,
            max: 24,
            divisions: 24,
            onDraft: (v) => _duckDraft = v,
            onCommit: (v) {
              _duckDraft = null;
              if (role != 'voice') controller.setSelectedDucking(v);
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('audio-fx-reset'),
              onPressed: () => controller.resetSelectedAudioFx(),
              icon: const Icon(Icons.restart_alt),
              label: Text(context.t('Reset EQ / noise / voice / ducking')),
            ),
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(context.t('Loudness normalisation'), style: TcType.title),
          const _Note(
            'Pick a target, then Measure: a loudnorm analysis pass '
            'measures this clip and the exact gain (true-peak '
            'capped) applies in preview and export. An unmeasured '
            'target applies nothing and warns.',
          ),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              ChoiceChip(
                key: const Key('audio-loudness-off'),
                label: Text(context.t('Off')),
                selected: clipLoudnessTargetLufs(clip) == null,
                onSelected: (_) => controller.setSelectedLoudnessTarget(null),
              ),
              for (final target in loudnessTargets)
                ChoiceChip(
                  key: Key('audio-loudness-${target.lufs.toStringAsFixed(0)}'),
                  label: Text(context.tKnown(target.label)),
                  selected: clipLoudnessTargetLufs(clip) == target.lufs,
                  onSelected: (_) =>
                      controller.setSelectedLoudnessTarget(target.lufs),
                ),
              FilledButton.icon(
                key: const Key('audio-loudness-measure'),
                onPressed:
                    clipLoudnessTargetLufs(clip) == null ||
                        controller.measuringLoudness
                    ? null
                    : () => controller.measureSelectedLoudness(),
                icon: const Icon(Icons.graphic_eq, size: 18),
                label: Text(
                  controller.measuringLoudness
                      ? 'Measuring…'
                      : 'Measure clip loudness',
                ),
              ),
            ],
          ),
          _Note(
            clipLoudnessGainDb(clip) != null
                ? 'Measured ${clip.properties['loudnessMeasuredLufs']} LUFS; '
                      'gain ${clipLoudnessGainDb(clip)!.toStringAsFixed(1)} dB '
                      'applied in preview and export.'
                : clipLoudnessTargetLufs(clip) != null
                ? 'Target set, not measured yet — no gain applied.'
                : 'Waveform peaks paint on timeline clips once '
                      'generated (cached by content hash).',
            key: const Key('audio-loudness-status'),
          ),
          Text(context.t('Project loudness (final mix)'), style: TcType.title),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              ChoiceChip(
                key: const Key('audio-project-loudness-off'),
                label: Text(context.t('Off')),
                selected: projectLoudnessTargetLufs(controller.project) == null,
                onSelected: (_) => controller.setProjectLoudnessTarget(null),
              ),
              for (final target in loudnessTargets)
                ChoiceChip(
                  key: Key(
                    'audio-project-loudness-${target.lufs.toStringAsFixed(0)}',
                  ),
                  label: Text(context.tKnown(target.label)),
                  selected:
                      projectLoudnessTargetLufs(controller.project) ==
                      target.lufs,
                  onSelected: (_) =>
                      controller.setProjectLoudnessTarget(target.lufs),
                ),
              FilledButton.icon(
                key: const Key('audio-project-loudness-measure'),
                onPressed:
                    projectLoudnessTargetLufs(controller.project) == null ||
                        controller.measuringLoudness
                    ? null
                    : () => controller.measureProjectLoudness(),
                icon: const Icon(Icons.equalizer, size: 18),
                label: Text(context.t('Measure project mix')),
              ),
            ],
          ),
          _Note(
            projectLoudnessGainDb(controller.project) != null
                ? 'Project gain '
                      '${projectLoudnessGainDb(controller.project)!.toStringAsFixed(1)} dB '
                      'on the final mix in preview and export.'
                : 'Project target applies to the whole final mix.',
            key: const Key('audio-project-loudness-status'),
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(context.t('Extract audio'), style: TcType.title),
          const _Note(
            'Render this clip\'s played audio window to WAV and '
            'place it on the audio track (original muted so audio '
            'is not doubled), or save it as a file. Volume/fades/EQ '
            'stay editable on the extracted clip.',
          ),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              FilledButton.icon(
                key: const Key('audio-extract-track'),
                onPressed: controller.extractingAudio
                    ? null
                    : () => controller.extractSelectedAudioToTrack(),
                icon: const Icon(Icons.call_split, size: 18),
                label: Text(context.t('Extract to audio track')),
              ),
            ],
          ),
          TextField(
            key: const Key('audio-extract-path'),
            controller: _extractPath,
            decoration: InputDecoration(
              labelText: context.t('Extract WAV to (.wav)'),
            ),
          ),
          const SizedBox(height: TcSpacing.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const Key('audio-extract-file'),
              onPressed: controller.extractingAudio
                  ? null
                  : () => controller.extractSelectedAudioToFile(
                      _extractPath.text,
                    ),
              icon: const Icon(Icons.audio_file_outlined, size: 18),
              label: Text(context.t('Extract to WAV file')),
            ),
          ),
          if (track?.type == core.TrackType.audio) ...[
            const SizedBox(height: TcSpacing.sm),
            Text(context.t('Music loop & beat trim'), style: TcType.title),
            _Note(
              controller.musicBpmOf(clip) == null
                  ? 'No BPM recorded on this clip. Set one to '
                        'beat-trim, or run Detect beats above; '
                        'looping works without it.'
                  : 'BPM ${controller.musicBpmOf(clip)!.round()} '
                        'recorded. Beat grid is anchored at the '
                        'clip start.',
            ),
            _slider(
              keyName: 'audio-music-bpm',
              label: context.t('BPM {0}', [
                (_bpmDraft ?? controller.musicBpmOf(clip) ?? 120).round(),
              ]),
              value: _bpmDraft ?? controller.musicBpmOf(clip) ?? 120,
              min: 30,
              max: 300,
              divisions: 270,
              onDraft: (v) => _bpmDraft = v,
              onCommit: (v) {
                _bpmDraft = null;
                controller.setSelectedMusicBpm(v.roundToDouble());
              },
            ),
            Wrap(
              spacing: TcSpacing.xs,
              runSpacing: TcSpacing.xs,
              children: [
                FilledButton.icon(
                  key: const Key('audio-loop-to-end'),
                  onPressed: () => controller.loopSelectedMusicToTimelineEnd(
                    beatTrim: _beatTrimMusic,
                  ),
                  icon: const Icon(Icons.repeat, size: 18),
                  label: Text(context.t('Loop to end of timeline')),
                ),
                OutlinedButton.icon(
                  key: const Key('audio-beat-trim'),
                  onPressed: controller.musicBpmOf(clip) == null
                      ? null
                      : controller.beatTrimSelectedMusic,
                  icon: const Icon(Icons.music_note_outlined, size: 18),
                  label: Text(context.t('Trim to beat grid')),
                ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
          ],
          if (track != null) ...[
            SwitchListTile(
              key: const Key('audio-track-mute'),
              dense: true,
              title: Text(
                context.t('Mute {0} track', [
                  track.name.isEmpty ? track.type.name : track.name,
                ]),
              ),
              value: track.muted,
              onChanged: (v) => controller.setTrackFlags(track.id, muted: v),
            ),
            SwitchListTile(
              key: const Key('audio-track-solo'),
              dense: true,
              title: Text(
                context.t('Solo {0} track', [
                  track.name.isEmpty ? track.type.name : track.name,
                ]),
              ),
              value: track.solo,
              onChanged: (v) => controller.setTrackFlags(track.id, solo: v),
            ),
          ],
        ],
        const Divider(),
        Text(context.t('Audio clips'), style: TcType.title),
        _ClipList(
          keyPrefix: 'audio',
          clips: controller.clipsOfType(core.TrackType.audio),
          controller: controller,
          emptyText: context.t('No audio clips on the timeline yet.'),
        ),
      ],
    );
  }
}

// --- Text -------------------------------------------------------------

class _TextSheet extends StatefulWidget {
  const _TextSheet({required this.controller});
  final EditorController controller;

  @override
  State<_TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends _SheetState<_TextSheet> {
  @override
  EditorController get controller => widget.controller;

  late final TextEditingController _field;
  String? _fontId;
  bool _bold = false;
  TextDecoration _decoration = TextDecoration.none;
  double _size = 0.06;
  double _textX = 0.05;
  double _textY = 0.08;
  int _colorArgb = 0xFFFFFFFF;
  int _seconds = 3;
  String? _textStyleId;
  List<assets.TextStylePreset> _textStyles = const [];
  String? _textStyleError;
  // Own in/out/loop animation presets (preview = export formulas).
  text.TextAnimationType _animIn = text.TextAnimationType.none;
  text.TextAnimationType _animOut = text.TextAnimationType.none;
  text.TextLoopAnimation _animLoop = text.TextLoopAnimation.none;
  double _animMs = 600;
  String? _animPresetId;

  core.Clip? get _editing {
    final clip = controller.selectedClip;
    if (clip == null) return null;
    return controller.trackOfClip(clip.id)?.type == core.TrackType.text
        ? clip
        : null;
  }

  @override
  void initState() {
    super.initState();
    final editing = _editing;
    _field = TextEditingController(text: editing?.text ?? '');
    if (editing != null) {
      _fontId = editing.properties['fontId'] as String?;
      _bold = editing.properties['fontBold'] == true;
      _decoration = textDecorationForClipOrNone(editing);
      _size = _propNum(
        editing,
        'fontSizeFraction',
        0.06,
      ).clamp(0.03, 0.12).toDouble();
      _textX = _propNum(editing, 'textX', 0.05);
      _textY = _propNum(editing, 'textY', 0.08);
      _textStyleId = editing.properties['textStyleId'] as String?;
      _colorArgb = _propNum(editing, 'textColorArgb', 0xFFFFFFFF).toInt();
      final anim = textAnimationForClipOrNone(editing);
      _animIn = anim.animationIn.type;
      _animOut = anim.animationOut.type;
      _animLoop = anim.loop;
      final dur = anim.animationIn.isActive
          ? anim.animationIn.duration
          : anim.animationOut.duration;
      if (dur > Duration.zero) {
        _animMs = dur.inMilliseconds.toDouble().clamp(200, 2000);
      }
    }
    loadLibraryTextStyles()
        .then((styles) {
          if (mounted) setState(() => _textStyles = styles);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _textStyleError = '$e');
        });
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  text.TextAnimationSet get _animationSet {
    text.TextAnimation anim(text.TextAnimationType type) => text.TextAnimation(
      type: type,
      duration: type == text.TextAnimationType.none
          ? Duration.zero
          : Duration(milliseconds: _animMs.round()),
      easing: type == text.TextAnimationType.typewriter
          ? text.AnimationEasing.linear
          : text.AnimationEasing.easeOut,
    );
    return text.TextAnimationSet(
      animationIn: anim(_animIn),
      animationOut: anim(_animOut),
      loop: _animLoop,
    );
  }

  Map<String, Object?> get _styleProperties => {
    'fontSizeFraction': _size,
    'textX': _textX,
    'textY': _textY,
    'textColorArgb': _colorArgb,
    'fontId': _fontId,
    'fontBold': _bold,
    'textBox': _decoration.backgroundEnabled,
    ..._decoration.toProperties(),
    'textStyleId': _textStyleId,
    textAnimationProperty: _animationSet.isActive
        ? _animationSet.toJson()
        : null,
  };

  void _applyAnimPreset(text.TextAnimationPreset preset) {
    setState(() {
      _animPresetId = preset.id;
      _animIn = preset.set.animationIn.type;
      _animOut = preset.set.animationOut.type;
      _animLoop = preset.set.loop;
      final dur = preset.set.animationIn.isActive
          ? preset.set.animationIn.duration
          : preset.set.animationOut.duration;
      if (dur > Duration.zero) {
        _animMs = dur.inMilliseconds.toDouble().clamp(200, 2000);
      }
    });
  }

  void _applyTextStyle(assets.TextStylePreset style) {
    setState(() {
      _textStyleId = style.id;
      _fontId = style.fontId;
      _bold = style.bold;
      _decoration = _decoration.copyWith(backgroundEnabled: style.box);
      _size = style.sizeFraction.clamp(0.03, 0.12).toDouble();
      _textX = style.x;
      _textY = style.y;
      _colorArgb = style.colorArgb;
    });
  }

  @override
  Widget build(BuildContext context) {
    final editing = _editing;
    return _SheetScaffold(
      sheetKey: const Key('text-sheet'),
      title: context.t('Text'),
      children: [
        const _Note(
          'Text is drawn over the preview and burned into export '
          'with the bundled OFL font pack (Gurmukhi/Devanagari are '
          'detected automatically). Added at the playhead; if that '
          'spot is taken it lands right after the clip there.',
        ),
        TextField(
          key: const Key('text-field'),
          controller: _field,
          maxLines: 2,
          decoration: InputDecoration(labelText: context.t('Text')),
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Own pack text styles'), style: TcType.label),
        if (_textStyleError != null)
          Text(
            context.t('Text styles failed to load: {0}', [_textStyleError]),
            key: const Key('text-style-error'),
            style: TcType.caption,
          )
        else if (_textStyles.isEmpty)
          Text(context.t('Loading text styles…'), style: TcType.caption)
        else
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              for (final style in _textStyles)
                ChoiceChip(
                  key: Key('text-style-${style.id}'),
                  label: Text(
                    style.sampleText.isEmpty
                        ? style.name
                        : '${style.name} · ${style.sampleText}',
                    style: TextStyle(
                      fontFamily: packFontFamily(style.fontId),
                      fontWeight: style.bold
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                  selected: _textStyleId == style.id,
                  onSelected: (_) => _applyTextStyle(style),
                ),
            ],
          ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Font'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final (label, id) in const <(String, String?)>[
              ('Auto script', null),
              ('Noto Sans', 'noto-sans'),
              ('Bebas Neue', 'bebas-neue'),
              ('Gurmukhi', 'noto-sans-gurmukhi'),
              ('Devanagari', 'noto-sans-devanagari'),
            ])
              ChoiceChip(
                key: Key('text-font-${id ?? 'auto'}'),
                label: Text(context.tKnown(label)),
                selected: _fontId == id,
                onSelected: (_) => setState(() {
                  _fontId = id;
                  _textStyleId = null;
                }),
              ),
          ],
        ),
        SwitchListTile(
          key: const Key('text-bold'),
          dense: true,
          title: Text(context.t('Bold')),
          value: _bold,
          onChanged: (v) => setState(() => _bold = v),
        ),
        Text(
          context.t('Stroke, shadow, glow, background'),
          style: TcType.label,
        ),
        const _Note(
          'Each property is controlled on its own and renders the '
          'same in preview and export.',
        ),
        _DecorationControls(
          keyPrefix: 'text',
          value: _decoration,
          onChanged: (d) => setState(() {
            _decoration = d;
            _textStyleId = null;
          }),
        ),
        Text(
          context.t('Size {0}% of height', [(_size * 100).round()]),
          style: TcType.label,
        ),
        Slider(
          key: const Key('text-size'),
          value: _size,
          min: 0.03,
          max: 0.12,
          divisions: 18,
          onChanged: (v) => setState(() => _size = v),
        ),
        Text(context.t('Position'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final (label, y) in const <(String, double)>[
              ('Top', 0.08),
              ('Centre', 0.45),
              ('Bottom', 0.8),
            ])
              ChoiceChip(
                key: Key('text-pos-${label.toLowerCase()}'),
                label: Text(context.tKnown(label)),
                selected: _textY == y,
                onSelected: (_) => setState(() => _textY = y),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        _ColorRow(
          keyPrefix: 'text',
          selectedArgb: _colorArgb,
          onSelected: (v) => setState(() => _colorArgb = v),
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Animation (own presets)'), style: TcType.title),
        const _Note(
          'In/out/loop animation plays in the preview at the '
          'playhead and is burned into export with the same '
          'formulas (fade, slide, scale, typewriter, bounce).',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final preset in text.textAnimationPresets)
              ChoiceChip(
                key: Key('text-anim-preset-${preset.id}'),
                label: Text(context.tKnown(preset.name)),
                selected: _animPresetId == preset.id,
                onSelected: (_) => _applyAnimPreset(preset),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('In animation'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final (label, type)
                in const <(String, text.TextAnimationType)>[
                  ('None', text.TextAnimationType.none),
                  ('Fade', text.TextAnimationType.fade),
                  ('Slide up', text.TextAnimationType.slideUp),
                  ('Slide left', text.TextAnimationType.slideLeft),
                  ('Scale', text.TextAnimationType.scale),
                  ('Typewriter', text.TextAnimationType.typewriter),
                  ('Bounce', text.TextAnimationType.bounce),
                ])
              ChoiceChip(
                key: Key('text-anim-in-${type.name}'),
                label: Text(context.tKnown(label)),
                selected: _animIn == type,
                onSelected: (_) => setState(() {
                  _animIn = type;
                  _animPresetId = null;
                }),
              ),
          ],
        ),
        Text(context.t('Out animation'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final (label, type)
                in const <(String, text.TextAnimationType)>[
                  ('None', text.TextAnimationType.none),
                  ('Fade', text.TextAnimationType.fade),
                  ('Slide down', text.TextAnimationType.slideDown),
                  ('Slide right', text.TextAnimationType.slideRight),
                  ('Scale', text.TextAnimationType.scale),
                  ('Typewriter', text.TextAnimationType.typewriter),
                  ('Bounce', text.TextAnimationType.bounce),
                ])
              ChoiceChip(
                key: Key('text-anim-out-${type.name}'),
                label: Text(context.tKnown(label)),
                selected: _animOut == type,
                onSelected: (_) => setState(() {
                  _animOut = type;
                  _animPresetId = null;
                }),
              ),
          ],
        ),
        Text(context.t('Loop animation'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final (label, loop)
                in const <(String, text.TextLoopAnimation)>[
                  ('None', text.TextLoopAnimation.none),
                  ('Pulse', text.TextLoopAnimation.pulse),
                  ('Bounce', text.TextLoopAnimation.bounce),
                  ('Fade', text.TextLoopAnimation.fade),
                  ('Sway', text.TextLoopAnimation.slide),
                ])
              ChoiceChip(
                key: Key('text-anim-loop-${loop.name}'),
                label: Text(context.tKnown(label)),
                selected: _animLoop == loop,
                onSelected: (_) => setState(() {
                  _animLoop = loop;
                  _animPresetId = null;
                }),
              ),
          ],
        ),
        Text(
          context.t('Animation duration {0}s', [
            (_animMs / 1000).toStringAsFixed(1),
          ]),
          style: TcType.label,
        ),
        Slider(
          key: const Key('text-anim-duration'),
          value: _animMs,
          min: 200,
          max: 2000,
          divisions: 18,
          onChanged: (v) => setState(() => _animMs = v),
        ),
        Text(
          context.t('Selected: {0}', [describeTextAnimation(_animationSet)]),
          key: const Key('text-anim-summary'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Duration'), style: TcType.label),
        _DurationRow(
          keyPrefix: 'text',
          seconds: _seconds,
          onSelected: (v) => setState(() => _seconds = v),
        ),
        const SizedBox(height: TcSpacing.md),
        if (editing != null) ...[
          FilledButton(
            key: const Key('text-save'),
            onPressed: () {
              final text = _field.text.trim();
              if (text.isEmpty) return;
              controller.updateClip(
                editing.id,
                text: text,
                label: text.split('\n').first,
                properties: _styleProperties,
                commandLabel: 'Edit text',
                status: 'Text updated (undoable).',
              );
              Navigator.of(context).pop();
            },
            child: Text(context.t('Save selected text clip')),
          ),
          const SizedBox(height: TcSpacing.sm),
        ],
        FilledButton(
          key: const Key('text-add'),
          onPressed: () {
            final added = controller.addTextClip(
              _field.text,
              duration: Duration(seconds: _seconds),
              fontSizeFraction: _size,
              textX: _textX,
              textY: _textY,
              colorArgb: _colorArgb,
              fontId: _fontId,
              bold: _bold,
              box: _decoration.backgroundEnabled,
              textStyleId: _textStyleId,
              animation: _animationSet,
              decoration: _decoration,
            );
            if (added != null) Navigator.of(context).pop();
          },
          child: Text(context.t('Add text at playhead')),
        ),
        const Divider(),
        Text(context.t('Text clips'), style: TcType.title),
        _ClipList(
          keyPrefix: 'text',
          clips: controller.clipsOfType(core.TrackType.text),
          controller: controller,
          emptyText: context.t('No text clips yet.'),
        ),
      ],
    );
  }
}

// --- Stickers ---------------------------------------------------------

class _StickersSheet extends StatefulWidget {
  const _StickersSheet({required this.controller});
  final EditorController controller;

  @override
  State<_StickersSheet> createState() => _StickersSheetState();
}

class _StickersSheetState extends _SheetState<_StickersSheet> {
  @override
  EditorController get controller => widget.controller;

  int _colorArgb = 0xFFE8E277;
  double _size = 0.09;
  int _seconds = 3;
  List<assets.WordSticker> _wordStickers = const [];
  String? _wordStickerError;
  List<AnimatedSticker> _animStickers = const [];
  List<String> _shapeStickerIds = kStarterStickerIds;
  String? _animStickerError;
  AnimStickerLoopMode _animLoopMode = AnimStickerLoopMode.loop;

  @override
  void initState() {
    super.initState();
    loadLibraryWordStickers()
        .then((stickers) {
          if (mounted) setState(() => _wordStickers = stickers);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _wordStickerError = '$e');
        });
    loadLibraryAnimatedStickers()
        .then((stickers) {
          if (mounted) setState(() => _animStickers = stickers);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _animStickerError = '$e');
        });
    loadLibraryShapeStickerIds()
        .then((ids) {
          if (mounted) setState(() => _shapeStickerIds = ids);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _wordStickerError = '$e');
        });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetScaffold(
      sheetKey: const Key('stickers-sheet'),
      title: context.t('Stickers'),
      children: [
        _Note(
          "TongCut's own word/symbol stickers, drawn with the "
          'bundled OFL fonts — no external sticker assets. Tap one '
          'to add it at the playhead; it shows in the preview and '
          'is burned into export.',
        ),
        _ColorRow(
          keyPrefix: 'sticker',
          selectedArgb: _colorArgb,
          onSelected: (v) => setState(() => _colorArgb = v),
        ),
        Text(
          context.t('Size {0}% of height', [(_size * 100).round()]),
          style: TcType.label,
        ),
        Slider(
          key: const Key('sticker-size'),
          value: _size,
          min: 0.04,
          max: 0.2,
          divisions: 16,
          onChanged: (v) => setState(() => _size = v),
        ),
        Text(context.t('Duration'), style: TcType.label),
        _DurationRow(
          keyPrefix: 'sticker',
          seconds: _seconds,
          onSelected: (v) => setState(() => _seconds = v),
        ),
        const SizedBox(height: TcSpacing.md),
        Wrap(
          spacing: TcSpacing.sm,
          runSpacing: TcSpacing.sm,
          children: [
            for (final sticker in stickerCatalogue)
              ActionChip(
                key: Key('sticker-${sticker.id}'),
                label: Text(
                  sticker.content,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: Color(_colorArgb),
                    fontFamily: sticker.fontId == 'bebas-neue'
                        ? 'Bebas Neue'
                        : 'Noto Sans',
                  ),
                ),
                onPressed: () {
                  controller.addStickerClip(
                    stickerId: sticker.id,
                    content: sticker.content,
                    fontId: sticker.fontId,
                    colorArgb: _colorArgb,
                    fontSizeFraction: _size,
                    duration: Duration(seconds: _seconds),
                  );
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Own pack word stickers'), style: TcType.label),
        Text(
          context.t(
            'Punjabi/Hindi/English words generated in-house; glyphs verified in the bundled OFL fonts, so preview and export drawtext show the same text — no emoji, no third-party stickers.',
          ),
          key: Key('pack-sticker-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        if (_wordStickerError != null)
          Text(
            context.t('Word stickers failed to load: {0}', [_wordStickerError]),
            key: const Key('pack-sticker-error'),
            style: TcType.caption,
          )
        else if (_wordStickers.isEmpty)
          Text(context.t('Loading word stickers…'), style: TcType.caption)
        else
          Wrap(
            spacing: TcSpacing.sm,
            runSpacing: TcSpacing.sm,
            children: [
              for (final sticker in _wordStickers)
                ActionChip(
                  key: Key('pack-sticker-${sticker.id}'),
                  label: Text(
                    sticker.content,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Color(_colorArgb),
                      fontFamily: packFontFamily(sticker.fontId),
                    ),
                  ),
                  onPressed: () {
                    controller.addStickerClip(
                      stickerId: 'pack-${sticker.id}',
                      content: sticker.content,
                      fontId: sticker.fontId,
                      colorArgb: _colorArgb,
                      fontSizeFraction: _size,
                      duration: Duration(seconds: _seconds),
                    );
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ),
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Own SVG shape stickers'), style: TcType.label),
        Text(
          context.t(
            'Geometric shapes generated in-house and bundled as SVG; the preview paints the artwork and export composites it as an in-app rasterised PNG overlay — no third-party stickers. Shape height is 3x the size slider.',
          ),
          key: Key('shape-sticker-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          runSpacing: TcSpacing.sm,
          children: [
            for (final id in _shapeStickerIds)
              InkWell(
                key: Key('shape-sticker-$id'),
                onTap: () {
                  controller.addShapeStickerClip(
                    shapeId: id,
                    sizeFraction: (_size * 3).clamp(0.12, 0.6),
                    duration: Duration(seconds: _seconds),
                  );
                  Navigator.of(context).pop();
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 56,
                      height: 56,
                      child: SvgStickerWidget(stickerId: id),
                    ),
                    Text(id, style: TcType.caption),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
        Text(context.t('Own animated stickers'), style: TcType.label),
        Text(
          context.t(
            'Keyframed vector stickers generated in-house; the previews below animate live, the editor preview animates with the playhead, and export composites the same frames — no third-party stickers. Size is 3x the size slider; duration and loop mode apply to the added clip.',
          ),
          key: Key('anim-sticker-note'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final mode in AnimStickerLoopMode.values)
              ChoiceChip(
                key: Key('anim-sticker-loop-${mode.name}'),
                label: Text(context.tKnown(mode.label)),
                selected: _animLoopMode == mode,
                onSelected: (_) => setState(() => _animLoopMode = mode),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        if (_animStickerError != null)
          Text(
            context.t('Animated stickers failed to load: {0}', [
              _animStickerError,
            ]),
            key: const Key('anim-sticker-error'),
            style: TcType.caption,
          )
        else if (_animStickers.isEmpty)
          Text(context.t('Loading animated stickers…'), style: TcType.caption)
        else
          Wrap(
            spacing: TcSpacing.sm,
            runSpacing: TcSpacing.sm,
            children: [
              for (final sticker in _animStickers)
                InkWell(
                  key: Key('anim-sticker-add-${sticker.id}'),
                  onTap: () {
                    controller.addAnimatedStickerClip(
                      animId: sticker.id,
                      label: sticker.name,
                      loopMode: _animLoopMode,
                      sizeFraction: (_size * 3).clamp(0.12, 0.6),
                      duration: Duration(seconds: _seconds),
                    );
                    Navigator.of(context).pop();
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 56,
                        height: 56,
                        child: AnimatedStickerWidget(stickerId: sticker.id),
                      ),
                      Text(context.tKnown(sticker.name), style: TcType.caption),
                    ],
                  ),
                ),
            ],
          ),
        // Loop-mode controls for animated clips already on the
        // timeline (undoable, same property preview/export read).
        for (final clip in controller.clipsOfType(core.TrackType.sticker))
          if (clip.properties['stickerAnimId'] is String)
            Padding(
              padding: const EdgeInsets.only(top: TcSpacing.sm),
              child: Wrap(
                spacing: TcSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    context.t('{0} loop:', [clip.label]),
                    style: TcType.caption,
                  ),
                  for (final mode in AnimStickerLoopMode.values)
                    ChoiceChip(
                      key: Key('anim-clip-loop-${clip.id}-${mode.name}'),
                      label: Text(context.tKnown(mode.label)),
                      selected:
                          controller.animatedStickerLoopOf(clip.id) == mode,
                      onSelected: (_) =>
                          controller.setAnimatedStickerLoop(clip.id, mode),
                    ),
                ],
              ),
            ),
        const Divider(),
        Text(context.t('Sticker clips'), style: TcType.title),
        _ClipList(
          keyPrefix: 'sticker',
          clips: controller.clipsOfType(core.TrackType.sticker),
          controller: controller,
          emptyText: context.t('No sticker clips yet.'),
        ),
      ],
    );
  }
}

// --- Effects ----------------------------------------------------------

class _EffectsSheet extends StatefulWidget {
  const _EffectsSheet({required this.controller});
  final EditorController controller;

  @override
  State<_EffectsSheet> createState() => _EffectsSheetState();
}

class _EffectsSheetState extends _SheetState<_EffectsSheet> {
  @override
  EditorController get controller => widget.controller;

  double? _blurDraft;
  double? _denoiseDraft;
  String _rangeEffect = 'blur';
  double _rangeStrength = 6;
  int _seconds = 3;

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    final track = clip == null ? null : controller.trackOfClip(clip.id);
    final clipCanTakeEffect =
        clip != null &&
        (track?.type == core.TrackType.video ||
            track?.type == core.TrackType.overlay);
    final blur = _blurDraft ?? _propNum(clip, 'blurSigma', 0);
    final denoise = _denoiseDraft ?? _propNum(clip, 'denoise', 0);
    return _SheetScaffold(
      sheetKey: const Key('effects-sheet'),
      title: context.t('Effects'),
      children: [
        const _Note(
          'Per-clip blur previews in the shader (measured parity '
          'vs export gblur); denoise previews as a labelled '
          'bilateral approximation of export nlmeans. Range '
          'effects apply over the whole frame in export and in '
          'preview where the whole-frame pass runs (otherwise '
          'base frame, labelled in the stage).',
        ),
        Text(context.t('Selected clip'), style: TcType.title),
        if (!clipCanTakeEffect)
          const _Note(
            'Select a video or overlay clip to set its blur and '
            'denoise.',
          )
        else ...[
          Text(context.tKnown(clip.label), style: TcType.bodySecondary),
          Text(
            context.t('Blur {0}', [blur.toStringAsFixed(1)]),
            style: TcType.label,
          ),
          Slider(
            key: const Key('effects-blur'),
            value: blur.clamp(0.0, 20.0).toDouble(),
            min: 0,
            max: 20,
            divisions: 40,
            onChanged: (v) => setState(() => _blurDraft = v),
            onChangeEnd: (v) {
              _blurDraft = null;
              controller.setSelectedEffectParams(blurSigma: v);
            },
          ),
          Text(
            context.t('Denoise {0}', [denoise.toStringAsFixed(1)]),
            style: TcType.label,
          ),
          Slider(
            key: const Key('effects-denoise'),
            value: denoise.clamp(0.0, 10.0).toDouble(),
            min: 0,
            max: 10,
            divisions: 20,
            onChanged: (v) => setState(() => _denoiseDraft = v),
            onChangeEnd: (v) {
              _denoiseDraft = null;
              controller.setSelectedEffectParams(denoise: v);
            },
          ),
          OutlinedButton(
            key: const Key('effects-clear-clip'),
            onPressed: () =>
                controller.setSelectedEffectParams(blurSigma: 0, denoise: 0),
            child: Text(context.t('Clear clip effects')),
          ),
        ],
        // Layer animation in/out/combo (every layer type) +
        // video/body/photo effect libraries (own presets).
        LayerAnimationSection(controller: controller),
        EffectLibrarySection(controller: controller),
        PluginEffectSection(controller: controller),
        // N4d: PiP overlay add + mask/chroma/blend/PiP/stabilize/
        // optical-flow for the selected clip (track_effects.dart).
        PipAddSection(controller: controller),
        TrackEffectsSection(controller: controller),
        const Divider(),
        Text(context.t('Effect range at playhead'), style: TcType.title),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final effect in const [
              'blur',
              'denoise',
              'vivid',
              'warm',
              'cool',
              'mono',
              'faded',
              'dramatic',
            ])
              ChoiceChip(
                key: Key('effect-range-$effect'),
                label: Text(context.tKnown(effect)),
                selected: _rangeEffect == effect,
                onSelected: (_) => setState(() => _rangeEffect = effect),
              ),
          ],
        ),
        if (_rangeEffect == 'blur' || _rangeEffect == 'denoise') ...[
          Text(
            context.t('Strength {0}', [_rangeStrength.toStringAsFixed(1)]),
            style: TcType.label,
          ),
          Slider(
            key: const Key('effect-range-strength'),
            value: _rangeStrength,
            min: 1,
            max: 20,
            divisions: 38,
            onChanged: (v) => setState(() => _rangeStrength = v),
          ),
        ],
        Text(context.t('Duration'), style: TcType.label),
        _DurationRow(
          keyPrefix: 'effect',
          seconds: _seconds,
          onSelected: (v) => setState(() => _seconds = v),
        ),
        const SizedBox(height: TcSpacing.md),
        FilledButton(
          key: const Key('effect-add'),
          onPressed: () {
            controller.addEffectClip(
              effect: _rangeEffect,
              strength: _rangeStrength,
              duration: Duration(seconds: _seconds),
            );
            Navigator.of(context).pop();
          },
          child: Text(context.t('Add effect range at playhead')),
        ),
        const Divider(),
        Text(context.t('Effect clips'), style: TcType.title),
        _ClipList(
          keyPrefix: 'effect',
          clips: controller.clipsOfType(core.TrackType.effect),
          controller: controller,
          emptyText: context.t('No effect-range clips yet.'),
        ),
      ],
    );
  }
}

// --- Captions ---------------------------------------------------------
//
// N4c: manual captions + SRT import/export + own style presets
// (tongcut_text). Auto captions are AI and skipped; the
// AiProvider.transcribe hook stays untouched.

class _CaptionsSheet extends StatefulWidget {
  const _CaptionsSheet({required this.controller});
  final EditorController controller;

  @override
  State<_CaptionsSheet> createState() => _CaptionsSheetState();
}

class _CaptionsSheetState extends _SheetState<_CaptionsSheet> {
  @override
  EditorController get controller => widget.controller;

  late final TextEditingController _field;
  late final TextEditingController _srtPath;
  late final TextEditingController _srtPaste;
  late final TextEditingController _srtExportPath;
  late final TextEditingController _vttPath;
  late final TextEditingController _vttPaste;
  late final TextEditingController _vttExportPath;
  int _seconds = 3;
  String? _srtPreview;
  String? _vttPreview;
  // Per-cue style (slice 6): this cue's own font/colour/size/
  // placement/decoration, overriding the track preset for one cue.
  double _cueSize = 0.05;
  int _cueColorArgb = 0xFFFFFFFF;
  bool _cueBold = false;
  String? _cueFontId;
  String _cueAlign = 'center';
  String _cuePosition = 'bottom';
  TextDecoration _cueDecoration = TextDecoration.none;
  bool _cueCustomized = false;
  bool _cueDirty = false;
  // Lyrics highlight over manual captions.
  bool _lyricsEnabled = false;
  int _lyricsHighlightArgb = 0xFFE8E277;
  double _lyricsDim = 0.45;
  bool _lyricsNeighbours = true;

  core.Clip? get _editing {
    final clip = controller.selectedClip;
    if (clip == null) return null;
    return controller.trackOfClip(clip.id)?.type == core.TrackType.caption
        ? clip
        : null;
  }

  void _initCueStyle() {
    final editing = _editing;
    final props =
        editing?.properties ??
        captionStyleProperties(controller.captionStylePreset);
    double number(String key, double fallback) {
      final v = props[key];
      return v is num ? v.toDouble() : fallback;
    }

    _cueSize = number('fontSizeFraction', 0.05).clamp(0.03, 0.12).toDouble();
    _cueColorArgb = number('textColorArgb', 0xFFFFFFFF).toInt();
    _cueBold = props['fontBold'] == true;
    _cueFontId = props['fontId'] as String?;
    _cueAlign = props['captionAlign'] as String? ?? 'center';
    _cuePosition = props['captionPosition'] as String? ?? 'bottom';
    _cueDecoration = editing != null
        ? textDecorationForClipOrNone(editing)
        : TextDecoration.fromClip(
            core.Clip(
              id: 'cue-style-base',
              start: Duration.zero,
              duration: const Duration(seconds: 1),
              label: context.t('cue style base'),
              properties: props,
            ),
          );
    _cueCustomized = editing != null && captionCueIsCustomized(editing);
    _cueDirty = false;
  }

  Map<String, Object?> get _cueStyleProperties => {
    'fontSizeFraction': _cueSize,
    'textColorArgb': _cueColorArgb,
    'fontBold': _cueBold,
    'fontId': _cueFontId,
    'captionAlign': _cueAlign,
    'captionPosition': _cuePosition,
    ..._cueDecoration.toProperties(),
  };

  void _cueChanged(void Function() change) => setState(() {
    change();
    _cueDirty = true;
  });

  @override
  @override
  void initState() {
    super.initState();
    _initCueStyle();
    _field = TextEditingController(text: _editing?.text ?? '');
    final lyrics = controller.lyricsSettings;
    if (lyrics != null) {
      _lyricsEnabled = lyrics.enabled;
      _lyricsHighlightArgb = lyrics.highlightColor.argb;
      _lyricsDim = lyrics.dimOpacity;
      _lyricsNeighbours = lyrics.showNeighbours;
    }
    _srtPath = TextEditingController();
    _srtPaste = TextEditingController();
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    _srtExportPath = TextEditingController(text: '$home/tongcut-captions.srt');
    _vttPath = TextEditingController();
    _vttPaste = TextEditingController();
    _vttExportPath = TextEditingController(text: '$home/tongcut-captions.vtt');
  }

  @override
  void dispose() {
    _field.dispose();
    _srtPath.dispose();
    _srtPaste.dispose();
    _srtExportPath.dispose();
    _vttPath.dispose();
    _vttPaste.dispose();
    _vttExportPath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editing = _editing;
    final preset = controller.captionStylePreset;
    final captionCount = controller.clipsOfType(core.TrackType.caption).length;
    return _SheetScaffold(
      sheetKey: const Key('captions-sheet'),
      title: context.tr(L10nKey.captions),
      children: [
        const _Note(
          'Manual captions only — auto captions are AI and skipped '
          'in this build. Captions show over the preview and are '
          'burned into export with the bundled font pack (script '
          'detected automatically, Gurmukhi/Devanagari included).',
        ),
        TextField(
          key: const Key('caption-field'),
          controller: _field,
          maxLines: 2,
          decoration: InputDecoration(labelText: context.t('Caption text')),
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Duration'), style: TcType.label),
        _DurationRow(
          keyPrefix: 'caption',
          seconds: _seconds,
          onSelected: (v) => setState(() => _seconds = v),
        ),
        const SizedBox(height: TcSpacing.md),
        if (editing != null) ...[
          FilledButton(
            key: const Key('caption-save'),
            onPressed: () {
              final text = _field.text.trim();
              if (text.isEmpty) return;
              if (_cueDirty || _cueCustomized) {
                controller.applyCaptionCueStyle(
                  editing.id,
                  _cueStyleProperties,
                  text: text,
                );
              } else {
                controller.updateClip(
                  editing.id,
                  text: text,
                  label: text.split('\n').first,
                  commandLabel: 'Edit caption',
                  status: 'Caption updated (undoable).',
                );
              }
              Navigator.of(context).pop();
            },
            child: Text(context.t('Save selected caption')),
          ),
          const SizedBox(height: TcSpacing.sm),
        ],
        FilledButton(
          key: const Key('caption-add'),
          onPressed: () {
            final added = controller.addCaptionClip(
              _field.text,
              duration: Duration(seconds: _seconds),
              cueStyleProperties: _cueDirty ? _cueStyleProperties : null,
            );
            if (added != null) Navigator.of(context).pop();
          },
          child: Text(context.tr(L10nKey.addCaptions)),
        ),
        const Divider(),
        Text(context.tr(L10nKey.textStyle), style: TcType.title),
        const _Note(
          'Own caption styles. Applying one restyles every caption '
          'clip without its own cue style (undoable; customized '
          'cues keep theirs) and is used for captions you add or '
          'import next; preview and export render the same style.',
        ),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final candidate in text.captionStylePresets)
              ChoiceChip(
                key: Key('caption-style-${candidate.id}'),
                avatar: CircleAvatar(
                  radius: 8,
                  backgroundColor: Color(candidate.style.color.argb),
                ),
                label: Text(context.tKnown(candidate.name)),
                selected: candidate.id == preset.id,
                onSelected: (_) =>
                    controller.applyCaptionStylePreset(candidate),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.xs),
        Text(
          preset.description,
          key: const Key('caption-style-description'),
          style: TcType.caption,
        ),
        // Live sample in the preset's own colours/font, including a
        // Gurmukhi line so the bundled script font is visible.
        const SizedBox(height: TcSpacing.sm),
        Container(
          key: const Key('caption-style-sample'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          color: preset.style.backgroundColor == null
              ? TcColors.carbon900
              : Color(preset.style.backgroundColor!.argb),
          child: Text(
            context.t('ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ · Caption sample'),
            textAlign: switch (preset.style.alignment) {
              text.TextAlignment.center ||
              text.TextAlignment.justify => TextAlign.center,
              text.TextAlignment.right => TextAlign.right,
              text.TextAlignment.left => TextAlign.left,
            },
            style: TextStyle(
              fontSize: 18,
              fontWeight: preset.style.font.weight >= 600
                  ? FontWeight.w700
                  : FontWeight.w400,
              color: Color(preset.style.color.argb),
              fontFamily: fontFamilyForLocale(TongLocale.pa),
              fontFamilyFallback: fontFallbackForLocale(TongLocale.pa),
              shadows: [
                if ((preset.style.stroke?.widthPx ?? 0) > 0)
                  for (final offset in const [
                    Offset(1.5, 0),
                    Offset(-1.5, 0),
                    Offset(0, 1.5),
                    Offset(0, -1.5),
                  ])
                    Shadow(
                      offset: offset,
                      color: Color(preset.style.stroke!.color.argb),
                    ),
                if (preset.style.shadow != null)
                  Shadow(
                    offset: Offset(
                      preset.style.shadow!.offsetXPx,
                      preset.style.shadow!.offsetYPx,
                    ),
                    color: Color(preset.style.shadow!.color.argb),
                  ),
              ],
            ),
          ),
        ),
        const Divider(),
        Text(
          editing != null ? 'This cue only' : 'New cue style (optional)',
          style: TcType.title,
        ),
        _Note(
          editing != null
              ? 'Style just the selected cue — font, colour, size, '
                    'placement, stroke, shadow, glow and background. '
                    'Other cues and the track style stay as they are; '
                    'applying a track style later keeps this cue. '
                    'Preview and export render the same.'
              : 'Leave untouched to use the track style above, or '
                    'change anything here and the caption you add '
                    'gets its own cue style.',
        ),
        Text(
          _cueCustomized
              ? 'Selected cue has its own style '
                    '(${_cueDecoration.describe()}).'
              : _cueDirty
              ? 'Cue style changed — save/apply to use it on this '
                    'cue only.'
              : 'Selected cue follows the track style.',
          key: const Key('caption-cue-summary'),
          style: TcType.caption,
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t('Cue size {0}% of height', [(_cueSize * 100).round()]),
          style: TcType.label,
        ),
        Slider(
          key: const Key('caption-cue-size'),
          value: _cueSize,
          min: 0.03,
          max: 0.12,
          divisions: 18,
          onChanged: (v) => _cueChanged(() => _cueSize = v),
        ),
        Text(context.t('Cue colour'), style: TcType.label),
        _ColorRow(
          keyPrefix: 'caption-cue',
          selectedArgb: _cueColorArgb,
          onSelected: (v) => _cueChanged(() => _cueColorArgb = v),
        ),
        SwitchListTile(
          key: const Key('caption-cue-bold'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(context.t('Cue bold')),
          value: _cueBold,
          onChanged: (v) => _cueChanged(() => _cueBold = v),
        ),
        Text(context.t('Cue font'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final (label, id) in const <(String, String?)>[
              ('Auto script', null),
              ('Noto Sans', 'noto-sans'),
              ('Bebas Neue', 'bebas-neue'),
              ('Gurmukhi', 'noto-sans-gurmukhi'),
              ('Devanagari', 'noto-sans-devanagari'),
            ])
              ChoiceChip(
                key: Key('caption-cue-font-${id ?? 'auto'}'),
                label: Text(context.tKnown(label)),
                selected: _cueFontId == id,
                onSelected: (_) => _cueChanged(() => _cueFontId = id),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(context.t('Cue alignment'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final align in const ['left', 'center', 'right'])
              ChoiceChip(
                key: Key('caption-cue-align-$align'),
                label: Text(context.tKnown(align)),
                selected: _cueAlign == align,
                onSelected: (_) => _cueChanged(() => _cueAlign = align),
              ),
          ],
        ),
        Text(context.t('Cue position'), style: TcType.label),
        Wrap(
          spacing: TcSpacing.xs,
          children: [
            for (final position in const ['top', 'center', 'bottom'])
              ChoiceChip(
                key: Key('caption-cue-pos-$position'),
                label: Text(context.tKnown(position)),
                selected: _cuePosition == position,
                onSelected: (_) => _cueChanged(() => _cuePosition = position),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.t('Cue stroke, shadow, glow, background'),
          style: TcType.label,
        ),
        _DecorationControls(
          keyPrefix: 'caption-cue',
          value: _cueDecoration,
          onChanged: (d) => _cueChanged(() => _cueDecoration = d),
        ),
        if (editing != null) ...[
          FilledButton(
            key: const Key('caption-cue-apply'),
            onPressed: () {
              controller.applyCaptionCueStyle(editing.id, _cueStyleProperties);
              setState(() {
                _cueCustomized = true;
                _cueDirty = false;
              });
            },
            child: Text(context.t('Apply style to this cue only')),
          ),
          if (_cueCustomized) ...[
            const SizedBox(height: TcSpacing.sm),
            OutlinedButton(
              key: const Key('caption-cue-reset'),
              onPressed: () {
                controller.resetCaptionCueStyle(editing.id);
                setState(_initCueStyle);
              },
              child: Text(context.t('Reset cue to track style')),
            ),
          ],
        ],
        const Divider(),
        Text(context.t('Lyrics highlight'), style: TcType.title),
        const _Note(
          'Lyrics-style line-by-line highlight from your manual '
          'captions: the current line is highlighted, previous and '
          'next lines are dimmed — same in preview and export. '
          'Multi-line cues highlight one line at a time across the '
          'cue. No auto captions (AI, skipped).',
        ),
        SwitchListTile(
          key: const Key('lyrics-enabled'),
          dense: true,
          title: Text(context.t('Lyrics mode')),
          value: _lyricsEnabled,
          onChanged: (v) => setState(() => _lyricsEnabled = v),
        ),
        Text(context.t('Highlight colour'), style: TcType.label),
        _ColorRow(
          keyPrefix: 'lyrics',
          selectedArgb: _lyricsHighlightArgb,
          onSelected: (v) => setState(() => _lyricsHighlightArgb = v),
        ),
        Text(
          context.t('Neighbour dim {0}%', [(100 - _lyricsDim * 100).round()]),
          style: TcType.label,
        ),
        Slider(
          key: const Key('lyrics-dim'),
          value: _lyricsDim,
          min: 0.1,
          max: 0.9,
          divisions: 16,
          onChanged: (v) => setState(() => _lyricsDim = v),
        ),
        SwitchListTile(
          key: const Key('lyrics-neighbours'),
          dense: true,
          title: Text(context.t('Show previous / next lines')),
          value: _lyricsNeighbours,
          onChanged: (v) => setState(() => _lyricsNeighbours = v),
        ),
        FilledButton(
          key: const Key('lyrics-apply'),
          onPressed: () {
            controller.applyLyricsSettings(
              text.LyricsSettings(
                enabled: _lyricsEnabled,
                highlightColor: text.TextColor(_lyricsHighlightArgb),
                dimOpacity: _lyricsDim,
                showNeighbours: _lyricsNeighbours,
              ),
            );
          },
          child: Text(context.t('Apply lyrics highlight to captions')),
        ),
        const Divider(),
        Text(context.t('SRT import'), style: TcType.title),
        const _Note(
          'Import an .srt file as caption clips at their authored '
          'times. Malformed or overlapping cues are rejected with '
          'the line named — nothing is imported on failure.',
        ),
        TextField(
          key: const Key('srt-import-path'),
          controller: _srtPath,
          decoration: InputDecoration(
            labelText: context.t('SRT file path (.srt)'),
            hintText: '/home/you/captions.srt',
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton(
              key: const Key('srt-import-file'),
              onPressed: () async {
                final navigator = Navigator.of(context);
                final imported = await controller.importSrtFile(_srtPath.text);
                if (imported > 0 && mounted) navigator.pop();
              },
              child: Text(context.t('Import SRT file')),
            ),
            OutlinedButton(
              key: const Key('srt-import-pick'),
              onPressed: controller.canPickMedia
                  ? () async {
                      final navigator = Navigator.of(context);
                      final imported = await controller.importSrtFromPicker();
                      if (imported > 0 && mounted) navigator.pop();
                    }
                  : null,
              child: Text(context.t('Pick .srt file')),
            ),
          ],
        ),
        if (!controller.canPickMedia)
          const _Note(
            'System file picker is not available on this platform; '
            'enter a path or paste SRT text below.',
          ),
        TextField(
          key: const Key('srt-paste-field'),
          controller: _srtPaste,
          maxLines: 5,
          decoration: InputDecoration(
            labelText: context.t('Paste SRT text'),
            hintText: '1\n00:00:00,000 --> 00:00:02,000\nHello',
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        FilledButton(
          key: const Key('srt-import-paste'),
          onPressed: () {
            final imported = controller.importSrt(_srtPaste.text);
            if (imported > 0) Navigator.of(context).pop();
          },
          child: Text(context.t('Import pasted SRT')),
        ),
        const Divider(),
        Text(context.t('SRT export'), style: TcType.title),
        _Note(
          captionCount == 0
              ? 'No caption clips yet — add or import captions first.'
              : '$captionCount caption cue(s) will be written as '
                    'canonical SRT (times + text; style stays in the '
                    'project for preview/export).',
        ),
        TextField(
          key: const Key('srt-export-path'),
          controller: _srtExportPath,
          decoration: InputDecoration(
            labelText: context.t('Export SRT to (.srt)'),
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton(
              key: const Key('srt-export-file'),
              onPressed: captionCount == 0
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final ok = await controller.exportSrtFile(
                        _srtExportPath.text,
                      );
                      if (ok && mounted) navigator.pop();
                    },
              child: Text(context.t('Export SRT file')),
            ),
            OutlinedButton(
              key: const Key('srt-export-preview'),
              onPressed: captionCount == 0
                  ? null
                  : () => setState(() => _srtPreview = controller.exportSrt()),
              child: Text(context.t('Preview SRT')),
            ),
          ],
        ),
        if (_srtPreview != null) ...[
          const SizedBox(height: TcSpacing.sm),
          SelectableText(
            _srtPreview!,
            key: const Key('srt-export-preview-text'),
            style: TcType.caption,
          ),
        ],
        const Divider(),
        Text(context.t('WebVTT import'), style: TcType.title),
        const _Note(
          'Import a .vtt file as caption clips at their authored '
          'times (cue ids and speakers kept). Malformed or '
          'overlapping cues are rejected with the line named — '
          'nothing is imported on failure.',
        ),
        TextField(
          key: const Key('vtt-import-path'),
          controller: _vttPath,
          decoration: InputDecoration(
            labelText: context.t('WebVTT file path (.vtt)'),
            hintText: '/home/you/captions.vtt',
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton(
              key: const Key('vtt-import-file'),
              onPressed: () async {
                final navigator = Navigator.of(context);
                final imported = await controller.importWebVttFile(
                  _vttPath.text,
                );
                if (imported > 0 && mounted) navigator.pop();
              },
              child: Text(context.t('Import WebVTT file')),
            ),
            OutlinedButton(
              key: const Key('vtt-import-pick'),
              onPressed: controller.canPickMedia
                  ? () async {
                      final navigator = Navigator.of(context);
                      final imported = await controller
                          .importWebVttFromPicker();
                      if (imported > 0 && mounted) navigator.pop();
                    }
                  : null,
              child: Text(context.t('Pick .vtt file')),
            ),
          ],
        ),
        TextField(
          key: const Key('vtt-paste-field'),
          controller: _vttPaste,
          maxLines: 5,
          decoration: InputDecoration(
            labelText: context.t('Paste WebVTT text'),
            hintText: 'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello',
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        FilledButton(
          key: const Key('vtt-import-paste'),
          onPressed: () {
            final imported = controller.importWebVtt(_vttPaste.text);
            if (imported > 0) Navigator.of(context).pop();
          },
          child: Text(context.t('Import pasted WebVTT')),
        ),
        const Divider(),
        Text(context.t('WebVTT export'), style: TcType.title),
        _Note(
          captionCount == 0
              ? 'No caption clips yet — add or import captions first.'
              : '$captionCount caption cue(s) will be written as '
                    'WebVTT with the current style block, cue ids '
                    'and speakers.',
        ),
        TextField(
          key: const Key('vtt-export-path'),
          controller: _vttExportPath,
          decoration: InputDecoration(
            labelText: context.t('Export WebVTT to (.vtt)'),
          ),
        ),
        const SizedBox(height: TcSpacing.sm),
        Wrap(
          spacing: TcSpacing.sm,
          children: [
            FilledButton(
              key: const Key('vtt-export-file'),
              onPressed: captionCount == 0
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final ok = await controller.exportWebVttFile(
                        _vttExportPath.text,
                      );
                      if (ok && mounted) navigator.pop();
                    },
              child: Text(context.t('Export WebVTT file')),
            ),
            OutlinedButton(
              key: const Key('vtt-export-preview'),
              onPressed: captionCount == 0
                  ? null
                  : () =>
                        setState(() => _vttPreview = controller.exportWebVtt()),
              child: Text(context.t('Preview WebVTT')),
            ),
          ],
        ),
        if (_vttPreview != null) ...[
          const SizedBox(height: TcSpacing.sm),
          SelectableText(
            _vttPreview!,
            key: const Key('vtt-export-preview-text'),
            style: TcType.caption,
          ),
        ],
        const Divider(),
        Text(context.t('Caption clips'), style: TcType.title),
        _ClipList(
          keyPrefix: 'caption',
          clips: controller.clipsOfType(core.TrackType.caption),
          controller: controller,
          emptyText: context.t('No caption clips yet.'),
        ),
      ],
    );
  }
}
