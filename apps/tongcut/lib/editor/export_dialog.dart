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

/// The dialog's confirmed choice.
class ExportSelection {
  const ExportSelection({
    required this.format,
    required this.tier,
    required this.fps,
    required this.audioBitrateKbps,
    required this.outputPath,
  });

  final ExportFormatOption format;
  final ResolutionTier tier;
  final int fps;
  final int audioBitrateKbps;

  /// Desktop output path (extension already matches the container);
  /// empty on mobile, where the gallery/Photos publish path is used.
  final String outputPath;
}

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

  ExportSelection get _selection => ExportSelection(
    format: _format,
    tier: _tier,
    fps: _fps,
    audioBitrateKbps: _format.container == ExportContainer.mp3
        ? _audioBitrateKbps
        : 192,
    outputPath: _pathController.text.trim(),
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
        Text(label, style: TcType.label),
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
                  decoration: const InputDecoration(labelText: 'Output file'),
                )
              else
                const Text(
                  'Saved to your gallery/Photos when the '
                  'export completes.',
                  key: Key('export-gallery-note'),
                  style: TcType.body,
                ),
              const SizedBox(height: TcSpacing.md),
              _chips<ExportFormatOption>(
                label: 'Format',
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
                  label: 'Audio bitrate',
                  values: const [128, 192, 320],
                  selected: _audioBitrateKbps,
                  text: (b) => '$b kbps',
                  keyId: (b) => 'export-audio-bitrate-$b',
                  onPick: (b) => _changed(() => _audioBitrateKbps = b),
                ),
              Text(
                '${preset.label} · about '
                '${estimateMb.toStringAsFixed(1)} MB for '
                '${widget.duration.inSeconds}s. The file appears '
                'only when export completes.',
                key: const Key('export-summary'),
                style: TcType.caption,
              ),
              const SizedBox(height: TcSpacing.sm),
              if (capability == null)
                const Text(
                  'Checking encoders on this device…',
                  key: Key('export-capability'),
                  style: TcType.caption,
                )
              else if (capability.issues.isEmpty)
                const Text(
                  'Encoder available on this device.',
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
          child: Text(context.tr(L10nKey.export)),
        ),
      ],
    );
  }
}
