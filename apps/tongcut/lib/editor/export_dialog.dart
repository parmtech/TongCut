import 'package:material_ui/material_ui.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import '../design/tokens.dart';
import '../l10n/app_locale.dart';

/// One selectable export format (codec + container pair). Only
/// combinations the preset model and the FFmpeg engine actually
/// support are offered; whether THIS device's FFmpeg has the
/// encoder is the capability check's job, shown in the dialog and
/// refusing the export when the encoder is missing (N5a).
class ExportFormatOption {
  const ExportFormatOption(this.id, this.label, this.codec, this.container);

  final String id;
  final String label;
  final VideoCodec codec;
  final ExportContainer container;

  bool get isAudioOnly => container.isAudioOnly;
}

const exportFormatOptions = <ExportFormatOption>[
  ExportFormatOption(
    'mp4-h264',
    'MP4 · H.264',
    VideoCodec.h264,
    ExportContainer.mp4,
  ),
  ExportFormatOption(
    'mp4-h265',
    'MP4 · H.265',
    VideoCodec.h265,
    ExportContainer.mp4,
  ),
  ExportFormatOption(
    'mov-h264',
    'MOV · H.264',
    VideoCodec.h264,
    ExportContainer.mov,
  ),
  ExportFormatOption(
    'mov-h265',
    'MOV · H.265',
    VideoCodec.h265,
    ExportContainer.mov,
  ),
  ExportFormatOption(
    'webm-vp9',
    'WebM · VP9',
    VideoCodec.vp9,
    ExportContainer.webm,
  ),
  ExportFormatOption(
    'mp4-av1',
    'MP4 · AV1',
    VideoCodec.av1,
    ExportContainer.mp4,
  ),
  // GIF's nominal preset codec is H.264; the gif encoder (with a
  // generated palette) is what actually runs, and there is no audio.
  ExportFormatOption('gif', 'GIF', VideoCodec.h264, ExportContainer.gif),
  ExportFormatOption(
    'mp3',
    'MP3 · audio only',
    VideoCodec.none,
    ExportContainer.mp3,
  ),
  ExportFormatOption(
    'wav',
    'WAV · audio only',
    VideoCodec.none,
    ExportContainer.wav,
  ),
];

/// What the user asked the export sheet to do.
enum ExportAction {
  /// One export with the chosen format/tier/fps.
  single,

  /// Batch: every ticked batch preset, queued in order.
  batch,

  /// Cover/thumbnail still (PNG/JPEG) at the chosen instant.
  cover,
}

/// One ticked batch preset: a format+tier pair queued as its own
/// job with [suffix] appended to the output filename.
class BatchExportChoice {
  const BatchExportChoice({
    required this.format,
    required this.tier,
    required this.suffix,
  });

  final ExportFormatOption format;
  final ResolutionTier tier;
  final String suffix;

  String get label => '${tier.label} ${format.label}';
}

/// Cover still choice: frame instant + image format + size tier.
class CoverExportChoice {
  const CoverExportChoice({
    required this.at,
    required this.container,
    required this.tier,
  });

  final Duration at;

  /// PNG or JPEG only.
  final ExportContainer container;
  final ResolutionTier tier;
}

/// The dialog's confirmed choice.
class ExportSelection {
  const ExportSelection({
    required this.format,
    required this.tier,
    required this.fps,
    required this.audioBitrateKbps,
    required this.outputPath,
    this.action = ExportAction.single,
    this.batch = const [],
    this.cover,
  });

  final ExportFormatOption format;
  final ResolutionTier tier;
  final int fps;
  final int audioBitrateKbps;

  /// Desktop output path (extension already matches the container);
  /// empty on mobile, where the gallery/Photos publish path is used.
  final String outputPath;

  final ExportAction action;

  /// Ticked batch presets (action == batch, non-empty).
  final List<BatchExportChoice> batch;

  /// Cover choice (action == cover, non-null).
  final CoverExportChoice? cover;
}

/// Batch presets offered as tick-boxes: the sizes/formats a
/// creator typically wants in one go. Each is capability-checked
/// again at enqueue; a refused item is reported, not dropped.
const batchExportOptions = <BatchExportChoice>[
  BatchExportChoice(
    format: ExportFormatOption(
      'mp4-h264',
      'MP4 · H.264',
      VideoCodec.h264,
      ExportContainer.mp4,
    ),
    tier: ResolutionTier.p1080,
    suffix: '-1080p',
  ),
  BatchExportChoice(
    format: ExportFormatOption(
      'mp4-h264',
      'MP4 · H.264',
      VideoCodec.h264,
      ExportContainer.mp4,
    ),
    tier: ResolutionTier.p720,
    suffix: '-720p',
  ),
  BatchExportChoice(
    format: ExportFormatOption(
      'mp4-h265',
      'MP4 · H.265',
      VideoCodec.h265,
      ExportContainer.mp4,
    ),
    tier: ResolutionTier.p1080,
    suffix: '-1080p-h265',
  ),
  BatchExportChoice(
    format: ExportFormatOption(
      'gif',
      'GIF',
      VideoCodec.h264,
      ExportContainer.gif,
    ),
    tier: ResolutionTier.p720,
    suffix: '-gif',
  ),
  BatchExportChoice(
    format: ExportFormatOption(
      'mp3',
      'MP3 · audio only',
      VideoCodec.none,
      ExportContainer.mp3,
    ),
    tier: ResolutionTier.p720,
    suffix: '-audio',
  ),
];

/// Export sheet (N5a): format (codec/container incl. H.265, MOV,
/// WebM, AV1, GIF, MP3/WAV audio-only), resolution tier (720p–4K),
/// frame rate and MP3 bitrate, with a live capability verdict from
/// the real encoder probe. A refused preset cannot be confirmed —
/// the reason is shown instead of failing mid-export.
class ExportDialog extends StatefulWidget {
  const ExportDialog({
    super.key,
    required this.presetFor,
    required this.checkCapability,
    required this.duration,
    this.initialPath = '',
    this.showPathField = true,
    this.initialFps = 30,
    this.initialFormatId,
    this.initialTier,
    this.initialCoverAt = Duration.zero,
  });

  /// Builds the canvas-shaped preset for a selection.
  final ExportPreset Function(ExportSelection selection) presetFor;

  /// Capability verdict for a preset (real encoder probe).
  final Future<CapabilityReport> Function(ExportPreset preset) checkCapability;

  /// Timeline duration, for the size estimate.
  final Duration duration;

  final String initialPath;
  final bool showPathField;
  final int initialFps;

  /// Settings defaults (export format/tier preselected). Unknown
  /// format ids fall back to the first option.
  final String? initialFormatId;
  final ResolutionTier? initialTier;

  /// Cover frame instant preselected (the editor playhead).
  final Duration initialCoverAt;

  @override
  State<ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<ExportDialog> {
  late ExportFormatOption _format;
  late ResolutionTier _tier;
  late int _fps;
  int _audioBitrateKbps = 192;
  late final TextEditingController _pathController;
  CapabilityReport? _capability;
  var _checkSerial = 0;

  // Batch tick-boxes (suffixes ticked) + cover choice.
  final Set<String> _batchTicked = {'-1080p', '-720p'};
  late double _coverSeconds;
  ExportContainer _coverContainer = ExportContainer.png;
  ResolutionTier _coverTier = ResolutionTier.p1080;

  ExportSelection get _selection => ExportSelection(
    format: _format,
    tier: _tier,
    fps: _fps,
    audioBitrateKbps: _format.container == ExportContainer.mp3
        ? _audioBitrateKbps
        : 192,
    outputPath: _pathController.text.trim(),
  );

  ExportSelection get _batchSelection => ExportSelection(
    format: _format,
    tier: _tier,
    fps: _fps,
    audioBitrateKbps: _audioBitrateKbps,
    outputPath: _pathController.text.trim(),
    action: ExportAction.batch,
    batch: [
      for (final option in batchExportOptions)
        if (_batchTicked.contains(option.suffix)) option,
    ],
  );

  ExportSelection get _coverSelection => ExportSelection(
    format: _format,
    tier: _tier,
    fps: _fps,
    audioBitrateKbps: _audioBitrateKbps,
    outputPath: _pathController.text.trim(),
    action: ExportAction.cover,
    cover: CoverExportChoice(
      at: Duration(milliseconds: (_coverSeconds * 1000).round()),
      container: _coverContainer,
      tier: _coverTier,
    ),
  );

  @override
  void initState() {
    super.initState();
    _format = exportFormatOptions.firstWhere(
      (f) => f.id == widget.initialFormatId,
      orElse: () => exportFormatOptions.first,
    );
    _tier = widget.initialTier ?? ResolutionTier.p720;
    _fps = kOfferedFps.contains(widget.initialFps) ? widget.initialFps : 30;
    _pathController = TextEditingController(text: widget.initialPath);
    final maxCover = widget.duration.inMilliseconds / 1000;
    _coverSeconds = (widget.initialCoverAt.inMilliseconds / 1000).clamp(
      0,
      maxCover > 0 ? maxCover : 0,
    );
    _recheck();
  }

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  Future<void> _recheck() async {
    final serial = ++_checkSerial;
    final report = await widget.checkCapability(widget.presetFor(_selection));
    if (!mounted || serial != _checkSerial) return;
    setState(() => _capability = report);
  }

  void _changed(void Function() update) {
    setState(() {
      update();
      _capability = null; // verdict is stale until the re-check lands
    });
    _recheck();
  }

  void _pickFormat(ExportFormatOption format) {
    _changed(() {
      _format = format;
      // Keep the typed path's extension naming the real container.
      final path = _pathController.text.trim();
      if (path.isNotEmpty) {
        final ext = '.${format.container.extension}';
        final slash = path.lastIndexOf('/');
        final dot = path.lastIndexOf('.');
        _pathController.text = dot > slash && dot > 0
            ? '${path.substring(0, dot)}$ext'
            : '$path$ext';
      }
    });
  }

  Widget _chips<T>({
    required String label,
    required List<T> values,
    required T selected,
    required String Function(T) text,
    required String Function(T) keyId,
    required ValueChanged<T> onPick,
    bool enabled = true,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tKnown(label), style: TcType.label),
        const SizedBox(height: TcSpacing.xs),
        Wrap(
          spacing: TcSpacing.xs,
          runSpacing: TcSpacing.xs,
          children: [
            for (final value in values)
              ChoiceChip(
                key: Key(keyId(value)),
                label: Text(text(value)),
                // Dark label on the Matte Lemon selected chip
                // (the theme's light chip label is unreadable there).
                labelStyle: TextStyle(
                  color: value == selected
                      ? TcColors.onMatteLemon
                      : TcColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
                selected: value == selected,
                onSelected: enabled ? (_) => onPick(value) : null,
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.md),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.presetFor(_selection);
    final capability = _capability;
    final refused = capability != null && !capability.canExport;
    final estimateMb = preset.estimateBytes(widget.duration) / 1048576;
    return AlertDialog(
      title: Text(context.tr(L10nKey.export)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.showPathField)
                TextField(
                  key: const Key('export-path-field'),
                  controller: _pathController,
                  decoration: InputDecoration(
                    labelText: context.t('Output file'),
                  ),
                )
              else
                Text(
                  context.t(
                    'Saved to your gallery/Photos when the export completes.',
                  ),
                  key: Key('export-gallery-note'),
                  style: TcType.body,
                ),
              const SizedBox(height: TcSpacing.md),
              _chips<ExportFormatOption>(
                label: context.t('Format'),
                values: exportFormatOptions,
                selected: _format,
                text: (f) => f.label,
                keyId: (f) => 'export-format-${f.id}',
                onPick: _pickFormat,
              ),
              _chips<ResolutionTier>(
                label: _format.isAudioOnly
                    ? '${context.tr(L10nKey.resolution)} '
                          '(not used for audio-only)'
                    : context.tr(L10nKey.resolution),
                values: ResolutionTier.values,
                selected: _tier,
                text: (t) => t.label,
                keyId: (t) => 'export-tier-${t.label}',
                onPick: (t) => _changed(() => _tier = t),
                enabled: !_format.isAudioOnly,
              ),
              _chips<int>(
                label: _format.isAudioOnly
                    ? '${context.tr(L10nKey.frameRate)} '
                          '(not used for audio-only)'
                    : context.tr(L10nKey.frameRate),
                values: kOfferedFps,
                selected: _fps,
                text: (f) => '$f fps',
                keyId: (f) => 'export-fps-$f',
                onPick: (f) => _changed(() => _fps = f),
                enabled: !_format.isAudioOnly,
              ),
              if (_format.container == ExportContainer.mp3)
                _chips<int>(
                  label: context.t('Audio bitrate'),
                  values: const [128, 192, 320],
                  selected: _audioBitrateKbps,
                  text: (b) => '$b kbps',
                  keyId: (b) => 'export-audio-bitrate-$b',
                  onPick: (b) => _changed(() => _audioBitrateKbps = b),
                ),
              Text(
                context.t(
                  '{0} · about {1} MB for {2}s. The file appears only when export completes.',
                  [
                    preset.label,
                    estimateMb.toStringAsFixed(1),
                    widget.duration.inSeconds,
                  ],
                ),
                key: const Key('export-summary'),
                style: TcType.caption,
              ),
              const Divider(),
              Text(context.t('Batch export'), style: TcType.label),
              Text(
                context.t(
                  'Tick every size/format you want; they queue in order and encode one at a time in the background while you keep editing.',
                ),
                style: TcType.caption,
              ),
              for (final option in batchExportOptions)
                CheckboxListTile(
                  key: Key('export-batch-${option.suffix}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(context.tKnown(option.label), style: TcType.body),
                  subtitle: Text(
                    '…${option.suffix}.${option.format.container.extension}',
                    style: TcType.caption,
                  ),
                  value: _batchTicked.contains(option.suffix),
                  onChanged: (ticked) => setState(() {
                    if (ticked ?? false) {
                      _batchTicked.add(option.suffix);
                    } else {
                      _batchTicked.remove(option.suffix);
                    }
                  }),
                ),
              FilledButton.tonal(
                key: const Key('export-batch-confirm'),
                onPressed: _batchTicked.isEmpty
                    ? null
                    : () => Navigator.of(context).pop(_batchSelection),
                child: Text(
                  context.t('Queue batch ({0}) in background', [
                    _batchTicked.length,
                  ]),
                ),
              ),
              const SizedBox(height: TcSpacing.md),
              const Divider(),
              Text(context.t('Cover / thumbnail'), style: TcType.label),
              Text(
                context.t(
                  'One frame from the finished video (same effects and text as the export), saved as PNG or JPEG.',
                ),
                style: TcType.caption,
              ),
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      key: const Key('export-cover-time'),
                      value: _coverSeconds,
                      min: 0,
                      max: widget.duration.inMilliseconds / 1000 > 0
                          ? widget.duration.inMilliseconds / 1000
                          : 1,
                      onChanged: widget.duration <= Duration.zero
                          ? null
                          : (v) => setState(() => _coverSeconds = v),
                    ),
                  ),
                  Text(
                    context.t('{0}s / {1}s', [
                      _coverSeconds.toStringAsFixed(1),
                      (widget.duration.inMilliseconds / 1000).toStringAsFixed(
                        1,
                      ),
                    ]),
                    key: const Key('export-cover-time-label'),
                    style: TcType.caption,
                  ),
                ],
              ),
              _chips<ExportContainer>(
                label: context.t('Cover format'),
                values: const [ExportContainer.png, ExportContainer.jpg],
                selected: _coverContainer,
                text: (c) => c.extension.toUpperCase(),
                keyId: (c) => 'export-cover-${c.extension}',
                onPick: (c) => setState(() => _coverContainer = c),
              ),
              _chips<ResolutionTier>(
                label: context.t('Cover size'),
                values: ResolutionTier.values,
                selected: _coverTier,
                text: (t) => t.label,
                keyId: (t) => 'export-cover-tier-${t.label}',
                onPick: (t) => setState(() => _coverTier = t),
              ),
              FilledButton.tonal(
                key: const Key('export-cover-confirm'),
                onPressed: widget.duration <= Duration.zero
                    ? null
                    : () => Navigator.of(context).pop(_coverSelection),
                child: Text(context.t('Queue cover export')),
              ),
              const SizedBox(height: TcSpacing.sm),
              if (capability == null)
                Text(
                  context.t('Checking encoders on this device…'),
                  key: Key('export-capability'),
                  style: TcType.caption,
                )
              else if (capability.issues.isEmpty)
                Text(
                  context.t('Encoder available on this device.'),
                  key: Key('export-capability'),
                  style: TcType.caption,
                )
              else
                Text(
                  capability.issues.map((i) => i.message).join('\n'),
                  key: const Key('export-capability'),
                  style: TcType.caption.copyWith(
                    color: refused
                        ? Theme.of(context).colorScheme.error
                        : TcColors.matteLemonDim,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr(L10nKey.cancel)),
        ),
        FilledButton(
          key: const Key('export-confirm'),
          // Honest refuse: a preset this device cannot encode, or
          // one whose capability is still being checked, cannot be
          // confirmed.
          onPressed: capability == null || refused
              ? null
              : () => Navigator.of(context).pop(_selection),
          child: Text(context.t('Queue export')),
        ),
      ],
    );
  }
}
