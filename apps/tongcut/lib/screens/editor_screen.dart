import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_text/tongcut_text.dart' as textanim;

import '../beauty/beauty_panel.dart';
import '../design/theme.dart';
import '../design/tokens.dart';
import '../editor/canvas_sheet.dart';
import '../editor/colour_sheet.dart';
import '../editor/editor_controller.dart';
import '../editor/export_dialog.dart';
import '../editor/export_planner.dart' show coverPresetForCanvas;
import '../editor/export_queue_panel.dart';
import '../editor/font_pack.dart';
import '../editor/layer_animation.dart';
import '../editor/clip_sheet.dart';
import '../editor/desktop_input.dart';
import '../editor/motion_sheet.dart';
import '../editor/animated_sticker.dart';
import '../editor/svg_sticker.dart';
import '../editor/track_effects.dart';
import '../editor/motion_tracking.dart';
import '../editor/text_animation.dart';
import '../editor/template_slot_sheet.dart';
import '../editor/text_decoration.dart';
import '../editor/tool_sheets.dart';
import '../l10n/app_locale.dart';
import '../settings/app_settings.dart';
import '../preview/gpu_preview.dart';
import '../preview/whole_frame_preview.dart';
import '../share/share_sheet.dart';
import 'media_picker_screen.dart';
import '../timeline/timeline_widget.dart';

/// One editor tool entry. Tools whose feature UI is not wired yet say
/// so honestly instead of pretending.
class _Tool {
  const _Tool(this.icon, this.id, this.labelKey, this.label, this.slice);
  final IconData icon;

  /// Stable id for dispatch — never the localized label, so tool
  /// taps work identically in EN/PA/HI.
  final String id;

  /// Catalog key for the label (N4c), or null when the catalog has
  /// no entry yet and [label] (English) is shown honestly.
  final L10nKey? labelKey;
  final String label;
  final String? slice; // null = wired in I1

  String localizedLabel(BuildContext context) =>
      labelKey == null ? label : context.tr(labelKey!);
}

const _tools = <_Tool>[
  _Tool(Icons.content_cut, 'edit', null, 'Edit', null),
  // L1: Audio/Text/Stickers/Effects/Captions sheets wired to real
  // timeline state (see editor/tool_sheets.dart).
  _Tool(Icons.audiotrack_outlined, 'audio', L10nKey.audio, 'Audio', null),
  _Tool(Icons.text_fields, 'text', L10nKey.text, 'Text', null),
  // Overlay = sticker/overlay sheet under its CapCut-style name.
  _Tool(Icons.layers_outlined, 'overlay', L10nKey.overlay, 'Overlay', null),
  _Tool(
    Icons.auto_awesome_outlined,
    'effects',
    L10nKey.effects,
    'Effects',
    null,
  ),
  _Tool(Icons.filter_outlined, 'filters', L10nKey.filters, 'Filters', null),
  // Adjust opens the colour sheet's Adjust/HSL/Curves sections.
  _Tool(Icons.tune, 'adjust', L10nKey.adjust, 'Adjust', null),
  _Tool(
    Icons.face_retouching_natural_outlined,
    'beauty',
    L10nKey.beauty,
    'Beauty',
    null,
  ),
  _Tool(
    Icons.closed_caption_outlined,
    'captions',
    L10nKey.captions,
    'Captions',
    null,
  ),
  // Canvas ratio lives in this sheet, not a permanent row.
  _Tool(Icons.aspect_ratio, 'canvas', L10nKey.canvas, 'Canvas', null),
  // Slice 7: template media-slot fill/replace/trim/clear.
  _Tool(
    Icons.dashboard_customize_outlined,
    'template',
    null,
    'Templates',
    null,
  ),
];

/// Editor (I1 end-to-end, J2 Android, K1 iOS): real import (ffprobe +
/// validation) → timeline edit (split/trim/reorder, undo/redo) →
/// preview frame + render-graph descriptor → export (preset +
/// capability check + FFmpeg encode with progress/cancel).
/// Desktop uses system FFmpeg + path import; Android/iOS use the
/// bundled LGPL FFmpeg, the system gallery/Photos/file picker for
/// import, and publish finished exports to the gallery/Photos.
class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    this.controller,
    this.onSaveAsTemplate,
    this.shareService,
    this.fileDropBridge,
    this.useNativeMenuBar,
  });

  /// Injectable for tests; the app creates a real one.
  final EditorController? controller;

  /// Saves the current project as the user's own template under the
  /// given name; returns a status message. Null hides the button
  /// (editor opened without a draft store behind it).
  final Future<String> Function(String name)? onSaveAsTemplate;

  /// Share-sheet service for the finished export file; injected
  /// in tests. Null uses the platform service (native sheet on
  /// Android/iOS/macOS, honest folder fallback on Windows/Linux).
  final ShareService? shareService;

  /// OS file drag-drop bridge (slice 8); injected in tests.
  /// Null creates the platform channel bridge.
  final FileDropBridge? fileDropBridge;

  /// Native menu bar override for tests; null = native on macOS
  /// (PlatformMenuBar), in-app MenuBar on other desktop/tablet
  /// layouts, none on phone.
  final bool? useNativeMenuBar;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late final EditorController _controller;
  late final ShareService _shareService =
      widget.shareService ?? PlatformShareService();
  late final bool _ownsController;
  late final FileDropBridge _fileDropBridge =
      widget.fileDropBridge ?? FileDropBridge();

  /// Timeline zoom shared by slider, keyboard and menus.
  double _pxPerSecond = 28;
  bool _showBinPanel = true;
  bool _showInspector = true;
  String _sideTab = 'tools';
  bool _osDragActive = false;

  bool get _nativeMenuBar => widget.useNativeMenuBar ?? Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? EditorController();
    _controller.addListener(_onChanged);
    // Slice 8: OS file drag-drop lands in the same import path
    // as picked files; refusals are summarised in the status bar.
    _fileDropBridge.listen(
      onFiles: (paths, refusedOverCap) {
        if (!mounted) return;
        setState(() => _osDragActive = false);
        _controller.importDroppedFiles(paths, refusedOverCap: refusedOverCap);
      },
      onDragState: (active) {
        if (mounted && active != _osDragActive) {
          setState(() => _osDragActive = active);
        }
      },
    );
    // Waveform peaks for clips already on the timeline (draft
    // reopen); imports trigger their own generation.
    _controller.ensureWaveformsForTimeline();
    // Slice 11: rebuild the bin from project media records;
    // missing/changed files surface in the banner + status.
    if (_controller.project.mediaAssets.isNotEmpty &&
        _controller.mediaBin.isEmpty) {
      _controller.restoreMediaBin();
    }
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Settings proxy toggle reaches a directly-opened editor too
    // (home also sets it when opening a draft).
    _controller.proxyEditingEnabled = context.appSettings.proxyEditing;
    _controller.importModeDefault = context.appSettings.importCopiesMedia
        ? core.MediaReferenceMode.copied
        : core.MediaReferenceMode.linked;
  }

  @override
  void dispose() {
    _fileDropBridge.dispose();
    _controller.removeListener(_onChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  Future<void> _importDialog() async {
    final pathController = TextEditingController();
    var mode = _controller.importModeDefault;
    final result =
        await showDialog<({String path, core.MediaReferenceMode mode})>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              title: Text(context.tr(L10nKey.importMedia)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    context.t('How should TongCut store imported media?'),
                    style: TcType.label,
                  ),
                  const SizedBox(height: TcSpacing.xs),
                  Wrap(
                    spacing: TcSpacing.xs,
                    children: [
                      ChoiceChip(
                        key: const Key('import-mode-linked'),
                        label: Text(context.t('Link original')),
                        selected: mode == core.MediaReferenceMode.linked,
                        onSelected: (_) => setDialogState(
                          () => mode = core.MediaReferenceMode.linked,
                        ),
                      ),
                      ChoiceChip(
                        key: const Key('import-mode-copied'),
                        label: Text(context.t('Copy into project')),
                        selected: mode == core.MediaReferenceMode.copied,
                        onSelected: (_) => setDialogState(
                          () => mode = core.MediaReferenceMode.copied,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: TcSpacing.xs),
                  Text(
                    mode == core.MediaReferenceMode.copied
                        ? 'Media is copied into TongCut project storage; '
                              'moving the original will not break the project.'
                        : 'The project references the original file; moving '
                              'or deleting it will need a relink. On '
                              'Android the link is a persistable system '
                              'grant; on iPhone/iPad linking uses the '
                              'Files picker with a bookmark (Photos '
                              'cannot link).',
                    style: TcType.caption,
                  ),
                  const SizedBox(height: TcSpacing.md),
                  FilledButton.icon(
                    key: const Key('import-gallery'),
                    onPressed: _controller.canPickMedia
                        ? () =>
                              Navigator.of(context)
                                  .pop((path: ' gallery', mode: mode))
                        : null,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(context.t('Gallery')),
                  ),
                  const SizedBox(height: TcSpacing.sm),
                  OutlinedButton.icon(
                    key: const Key('import-files'),
                    onPressed: _controller.canPickMedia
                        ? () =>
                              Navigator.of(context)
                                  .pop((path: ' files', mode: mode))
                        : null,
                    icon: const Icon(Icons.folder_open_outlined),
                    label: Text(context.t('Files')),
                  ),
                  if (!_controller.canPickMedia) ...[
                    const SizedBox(height: TcSpacing.sm),
                    Text(
                      context.t(
                        'Gallery/Files picker is not available on this platform; enter a path below.',
                      ),
                      style: TcType.caption,
                    ),
                  ],
                  const SizedBox(height: TcSpacing.md),
                  TextField(
                    key: const Key('import-path-field'),
                    controller: pathController,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: context.t('Media file path'),
                      hintText: '/home/you/Videos/clip.mp4',
                    ),
                    onSubmitted: (v) =>
                        Navigator.of(context).pop((path: v, mode: mode)),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.tr(L10nKey.cancel)),
                ),
                FilledButton(
                  key: const Key('import-confirm'),
                  onPressed: () =>
                      Navigator.of(context)
                          .pop((path: pathController.text, mode: mode)),
                  child: Text(context.t('Import')),
                ),
              ],
            ),
          ),
        );
    if (result == null) return;
    if (result.path == ' gallery') {
      await _controller.importFromPicker(gallery: true, mode: result.mode);
    } else if (result.path == ' files') {
      await _controller.importFromPicker(gallery: false, mode: result.mode);
    } else if (result.path.trim().isNotEmpty) {
      await _controller.importFile(result.path, mode: result.mode);
    }
  }

  /// Slice 19: media picker grid first (gallery/files staging,
  /// order badges, big Add). The typed-path/mode dialog remains
  /// on the desktop menu/keyboard import action.
  Future<void> _openPicker() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MediaPickerScreen(controller: _controller),
      ),
    );
  }

  /// Missing/changed media repair (slice 11): list every file,
  /// relink one by path (warnings need explicit confirmation),
  /// relink all from a folder, or accept a changed file.
  Future<void> _relinkDialog() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _RelinkDialog(controller: _controller),
    );
  }

  Future<void> _saveAsTemplateDialog() async {
    final nameController = TextEditingController(
      text: _controller.project.name,
    );
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Save as template')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.t(
                'Your media becomes placeholder slots; text, timing, effects and bundled own music are kept. The template can be reused and exported as a shareable file.',
              ),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.md),
            TextField(
              key: const Key('save-template-name-field'),
              controller: nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: context.t('Template name'),
              ),
              onSubmitted: (v) => Navigator.of(context).pop(v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr(L10nKey.cancel)),
          ),
          FilledButton(
            key: const Key('save-template-confirm'),
            onPressed: () => Navigator.of(context).pop(nameController.text),
            child: Text(context.t('Save template')),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final message = await widget.onSaveAsTemplate!(name.trim());
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.tStrict(message))));
  }

  Future<void> _exportDialog() async {
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final defaults = context.appSettings;
    final defaultExt = exportFormatOptions
        .firstWhere(
          (f) => f.id == defaults.exportFormatId,
          orElse: () => exportFormatOptions.first,
        )
        .container
        .extension;
    final selection = await showDialog<ExportSelection>(
      context: context,
      builder: (context) => ExportDialog(
        initialPath: '$home/tongcut-export.$defaultExt',
        initialFormatId: defaults.exportFormatId,
        initialTier: defaults.exportTier,
        showPathField: !_controller.canPublishToGallery,
        initialFps: _controller.project.fps,
        duration: _controller.exportDuration,
        initialCoverAt: _controller.playhead,
        presetFor: (sel) => _controller.presetForExport(
          tier: sel.tier,
          fps: sel.fps,
          videoCodec: sel.format.codec,
          container: sel.format.container,
          audioBitrateKbps: sel.audioBitrateKbps,
        ),
        checkCapability: _controller.checkCapability,
      ),
    );
    if (selection == null) return;
    // Export-completion: single, batch and cover all enqueue
    // into the background queue and return immediately — the
    // editor stays usable while they encode one at a time.
    // Refused items (capability/duplicate path) are reported,
    // never silently dropped.
    final ExportEnqueueResult result;
    switch (selection.action) {
      case ExportAction.single:
        final preset = _controller.presetForExport(
          tier: selection.tier,
          fps: selection.fps,
          videoCodec: selection.format.codec,
          container: selection.format.container,
          audioBitrateKbps: selection.audioBitrateKbps,
        );
        result = _controller.canPublishToGallery
            ? await _controller.enqueueGalleryExports([
                (preset: preset, suffix: '', coverAt: null),
              ])
            : await _controller.enqueueExports([
                ExportQueueRequest(
                  preset: preset,
                  finalOutputPath: selection.outputPath,
                ),
              ]);
      case ExportAction.batch:
        final items = [
          for (final choice in selection.batch)
            (
              preset: _controller.presetForExport(
                tier: choice.tier,
                fps: selection.fps,
                videoCodec: choice.format.codec,
                container: choice.format.container,
                audioBitrateKbps: selection.audioBitrateKbps,
              ),
              suffix: choice.suffix,
              coverAt: null as Duration?,
            ),
        ];
        if (_controller.canPublishToGallery) {
          result = await _controller.enqueueGalleryExports(items);
        } else {
          // Desktop batch: derive each filename from the typed
          // base path + the preset suffix, extension naming the
          // real container.
          final base = selection.outputPath;
          final slash = base.lastIndexOf('/');
          final dot = base.lastIndexOf('.');
          final stem = dot > slash && dot > 0 ? base.substring(0, dot) : base;
          result = await _controller.enqueueExports([
            for (final item in items)
              ExportQueueRequest(
                preset: item.preset,
                finalOutputPath:
                    '$stem${item.suffix}.'
                    '${item.preset.container.extension}',
              ),
          ]);
        }
      case ExportAction.cover:
        final cover = selection.cover!;
        final preset = coverPresetForCanvas(
          _controller.project.canvas,
          tier: cover.tier,
          container: cover.container,
        );
        if (_controller.canPublishToGallery) {
          result = await _controller.enqueueGalleryExports([
            (preset: preset, suffix: '-cover', coverAt: cover.at),
          ]);
        } else {
          final base = selection.outputPath;
          final slash = base.lastIndexOf('/');
          final dot = base.lastIndexOf('.');
          final stem = dot > slash && dot > 0 ? base.substring(0, dot) : base;
          result = await _controller.enqueueExports([
            ExportQueueRequest(
              preset: preset,
              finalOutputPath: '$stem-cover.${cover.container.extension}',
              coverAt: cover.at,
            ),
          ]);
        }
    }
    if (!mounted) return;
    final message = result.jobs.isEmpty
        ? 'Export refused: ${result.refusals.join(' ')}'
        : result.refusals.isEmpty
        ? '${result.jobs.length} export(s) queued in the background.'
        : '${result.jobs.length} queued; refused: '
              '${result.refusals.join(' ')}';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.tStrict(message)),
        action: result.jobs.isEmpty
            ? null
            : SnackBarAction(
                key: const Key('export-queue-snackbar'),
                label: context.t('Queue'),
                onPressed: () => showExportQueuePanel(context, _controller),
              ),
      ),
    );
  }

  /// Shares the last completed export file through the platform
  /// share sheet (Android/iOS/macOS) or the honest folder fallback
  /// (Windows/Linux). The result message states what happened.
  Future<void> _shareExport() async {
    final path = _controller.lastExportedFilePath;
    if (path == null) return;
    final result = await _shareService.shareFile(
      path,
      subject: _controller.project.name,
      text: 'Made with TongCut',
    );
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tStrict(result.message))));
    }
  }

  void _toolTap(_Tool tool) {
    switch (tool.id) {
      case 'edit':
        if (_controller.selectedClip == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.t(
                  'Select a clip, then edit keyframes, speed and transitions (split/trim/reorder on the timeline)',
                ),
              ),
            ),
          );
        } else {
          showMotionSheet(context, _controller);
        }
      case 'filters':
        _filterSheet();
      case 'audio':
        showAudioSheet(context, _controller);
      case 'text':
        showTextSheet(context, _controller);
      case 'overlay':
        showStickersSheet(context, _controller);
      case 'adjust':
        _filterSheet();
      case 'effects':
        showEffectsSheet(context, _controller);
      case 'captions':
        showCaptionsSheet(context, _controller);
      case 'beauty':
        _beautySheet();
      case 'canvas':
        showCanvasSheet(context, _controller);
      case 'template':
        showTemplateSlotSheet(context, _controller);
      default:
        showComingIn(
          context,
          tool.localizedLabel(context),
          tool.slice ?? 'later',
        );
    }
  }

  void _filterSheet() {
    final clip = _controller.selectedClip;
    if (clip == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.t('Select a clip, then apply a filter')),
        ),
      );
      return;
    }
    // N4a: presets + Adjust/HSL/Curves/LUT grade sheet.
    showColourSheet(context, _controller);
  }

  void _beautySheet() {
    final clip = _controller.selectedClip;
    if (clip == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.t('Select a clip, then apply beauty'))),
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.92,
        child: BeautyPanel(
          initialSettings: _controller.selectedBeauty,
          onCommit: _controller.setSelectedBeauty,
          frameLoader: _controller.extractSelectedBeautyFrame,
          detector: _controller.beautyDetector,
        ),
      ),
    );
  }

  /// One dispatch for keyboard shortcuts, native menus and the
  /// in-app menu bar — identical actions to the touch UI.
  void _onEditorAction(EditorActionId id) {
    final controller = _controller;
    switch (id) {
      case EditorActionId.undo:
        if (controller.canUndo) controller.undo();
      case EditorActionId.redo:
        if (controller.canRedo) controller.redo();
      case EditorActionId.split:
        controller.splitSelectedAtPlayhead();
      case EditorActionId.deleteClip:
        final clip = controller.selectedClip;
        if (clip != null) controller.deleteClip(clip.id);
      case EditorActionId.rippleDelete:
        final clip = controller.selectedClip;
        if (clip != null) controller.deleteClip(clip.id, ripple: true);
      case EditorActionId.duplicate:
        controller.duplicateSelectedClip();
      case EditorActionId.playPause:
        controller.togglePlay();
      case EditorActionId.seekBack:
        controller.seekBy(const Duration(seconds: -5));
      case EditorActionId.seekForward:
        controller.seekBy(const Duration(seconds: 5));
      case EditorActionId.frameBack:
        controller.seekBy(-controller.frameStep);
      case EditorActionId.frameForward:
        controller.seekBy(controller.frameStep);
      case EditorActionId.seekStart:
        controller.setPlayhead(Duration.zero);
      case EditorActionId.seekEnd:
        controller.setPlayhead(controller.timeline.duration);
      case EditorActionId.zoomIn:
        setState(() => _pxPerSecond = (_pxPerSecond * 1.25).clamp(8, 80));
      case EditorActionId.zoomOut:
        setState(() => _pxPerSecond = (_pxPerSecond / 1.25).clamp(8, 80));
      case EditorActionId.zoomReset:
        setState(() => _pxPerSecond = 28);
      case EditorActionId.importMedia:
        if (!controller.busy) _importDialog();
      case EditorActionId.exportMedia:
        _exportDialog();
      case EditorActionId.saveTemplate:
        if (widget.onSaveAsTemplate != null) {
          _saveAsTemplateDialog();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.t(
                  'Drafts autosave as you edit; save-as-template is available from a saved draft.',
                ),
              ),
            ),
          );
        }
      case EditorActionId.addMarker:
        controller.addMarkerAtPlayhead();
      case EditorActionId.previousMarker:
        controller.jumpMarker(next: false);
      case EditorActionId.nextMarker:
        controller.jumpMarker(next: true);
      case EditorActionId.previousClip:
        controller.selectAdjacentClip(next: false);
      case EditorActionId.nextClip:
        controller.selectAdjacentClip(next: true);
      case EditorActionId.shortcutsHelp:
        showShortcutsHelp(context);
    }
  }

  /// Menu structure shared by the native macOS menu bar and the
  /// in-app menu bar, so both invoke exactly the same actions
  /// with the same enabled state.
  List<_MenuGroup> _menuGroups() {
    final controller = _controller;
    final hasClip = controller.selectedClip != null;
    _MenuEntry action(EditorActionId id, {bool enabled = true}) =>
        _MenuEntry(label: shortcutFor(id).label, action: id, enabled: enabled);
    return [
      _MenuGroup('File', [
        action(EditorActionId.importMedia, enabled: !controller.busy),
        _MenuEntry(
          label: context.t('Add sample clip'),
          enabled: !controller.busy,
          onPressed: () => controller.addSampleClip(),
        ),
        action(
          EditorActionId.saveTemplate,
          enabled: widget.onSaveAsTemplate != null,
        ),
        action(EditorActionId.exportMedia),
        _MenuEntry(
          label: context.t('Export queue'),
          onPressed: () => showExportQueuePanel(context, controller),
        ),
      ]),
      _MenuGroup('Edit', [
        action(EditorActionId.undo, enabled: controller.canUndo),
        action(EditorActionId.redo, enabled: controller.canRedo),
        action(EditorActionId.split, enabled: hasClip),
        action(EditorActionId.duplicate, enabled: hasClip),
        action(EditorActionId.deleteClip, enabled: hasClip),
        action(EditorActionId.rippleDelete, enabled: hasClip),
        action(EditorActionId.addMarker),
      ]),
      _MenuGroup('Playback', [
        action(EditorActionId.playPause),
        action(EditorActionId.seekBack),
        action(EditorActionId.seekForward),
        action(EditorActionId.frameBack),
        action(EditorActionId.frameForward),
        action(EditorActionId.seekStart),
        action(EditorActionId.seekEnd),
        action(EditorActionId.previousMarker),
        action(EditorActionId.nextMarker),
        action(EditorActionId.previousClip),
        action(EditorActionId.nextClip),
      ]),
      _MenuGroup('View', [
        action(EditorActionId.zoomIn),
        action(EditorActionId.zoomOut),
        action(EditorActionId.zoomReset),
        _MenuEntry(
          label: _showBinPanel
              ? 'Hide media bin panel'
              : 'Show media bin panel',
          onPressed: () => setState(() => _showBinPanel = !_showBinPanel),
        ),
        _MenuEntry(
          label: _showInspector
              ? context.t('Hide inspector')
              : context.t('Show inspector'),
          onPressed: () => setState(() => _showInspector = !_showInspector),
        ),
        action(EditorActionId.shortcutsHelp),
      ]),
    ];
  }

  SingleActivator? _menuActivator(EditorActionId? id) {
    if (id == null) return null;
    final activators = shortcutFor(id).activators.whereType<SingleActivator>();
    // Native menus display the Cmd variant on macOS, Ctrl elsewhere.
    for (final activator in activators) {
      if (_nativeMenuBar ? activator.meta : activator.control) {
        return activator;
      }
    }
    return activators.firstOrNull;
  }

  List<PlatformMenuItem> _platformMenus() => [
    for (final group in _menuGroups())
      PlatformMenu(
        label: group.label,
        menus: [
          for (final entry in group.entries)
            PlatformMenuItem(
              label: entry.label,
              shortcut: _menuActivator(entry.action),
              onSelected: entry.enabled
                  ? () => entry.action != null
                        ? _onEditorAction(entry.action!)
                        : entry.onPressed?.call()
                  : null,
            ),
        ],
      ),
  ];

  Widget _menuBar() {
    return Align(
      alignment: Alignment.centerLeft,
      child: MenuBar(
        key: const Key('editor-menu-bar'),
        children: [
          for (final group in _menuGroups())
            SubmenuButton(
              key: Key('menu-${group.label.toLowerCase()}'),
              menuChildren: [
                for (final entry in group.entries)
                  MenuItemButton(
                    key: Key('menu-item-${entry.action?.name ?? entry.label}'),
                    shortcut: _menuActivator(entry.action),
                    onPressed: entry.enabled
                        ? () => entry.action != null
                              ? _onEditorAction(entry.action!)
                              : entry.onPressed?.call()
                        : null,
                    child: Text(context.tKnown(entry.label)),
                  ),
              ],
              child: Text(context.tKnown(group.label)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = TcBreakpoints.of(context);
    final controller = _controller;
    final scaffold = Scaffold(
      key: Key('editor-${layout.name}'),
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: context.t('Back to home'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Semantics(
          container: true,
          header: true,
          label: context.tKnown(controller.project.name),
          child: ExcludeSemantics(
            child: Text(
              context.tKnown(controller.project.name),
              style: TcType.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        actions: [
          IconButton(
            key: const Key('import-button'),
            icon: const Icon(Icons.file_open_outlined),
            tooltip: context.tr(L10nKey.importMedia),
            onPressed: controller.busy
                ? null
                : (controller.canPickMedia ? _openPicker : _importDialog),
          ),
          IconButton(
            key: const Key('sample-button'),
            icon: const Icon(Icons.science_outlined),
            tooltip: context.t('Add sample clip'),
            onPressed: controller.busy
                ? null
                : () => controller.addSampleClip(),
          ),
          if (widget.onSaveAsTemplate != null)
            IconButton(
              key: const Key('save-template-button'),
              icon: const Icon(Icons.bookmark_add_outlined),
              tooltip: context.t('Save as template'),
              onPressed: _saveAsTemplateDialog,
            ),
          IconButton(
            key: const Key('undo-button'),
            icon: const Icon(Icons.undo),
            tooltip: context.tr(L10nKey.undo),
            onPressed: controller.canUndo ? controller.undo : null,
          ),
          IconButton(
            key: const Key('redo-button'),
            icon: const Icon(Icons.redo),
            tooltip: context.tr(L10nKey.redo),
            onPressed: controller.canRedo ? controller.redo : null,
          ),
          IconButton(
            key: const Key('share-export-button'),
            icon: const Icon(Icons.share_outlined),
            tooltip: controller.lastExportedFilePath == null
                ? context.t('Share exported file (export first)')
                : _shareService.hasNativeShareSheet
                ? context.t('Share exported file')
                : context.t(
                    'Share exported file (opens folder — no native '
                    'share sheet on {0} yet)',
                    [_shareService.platform.label],
                  ),
            onPressed: controller.lastExportedFilePath == null
                ? null
                : _shareExport,
          ),
          // Phone app bar is full (overflow at 390px): the queue
          // is reachable there via the status-bar Queue button
          // while active and the queued snackbar action.
          if (!layout.isPhone)
            IconButton(
              key: const Key('export-queue-button'),
              icon: Badge(
                isLabelVisible: controller.exportQueue.jobs.any(
                  (j) =>
                      j.state == ExportJobState.queued ||
                      j.state == ExportJobState.running ||
                      j.state == ExportJobState.paused,
                ),
                label: Text(
                  '${controller.exportQueue.jobs.where((j) => j.state == ExportJobState.queued || j.state == ExportJobState.running || j.state == ExportJobState.paused).length}',
                ),
                child: const Icon(Icons.queue_outlined),
              ),
              tooltip: context.t('Export queue (batch / background / cover)'),
              onPressed: () => showExportQueuePanel(context, controller),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
            child: layout.isPhone
                ? IconButton.filled(
                    key: const Key('export-button'),
                    tooltip: context.tr(L10nKey.export),
                    onPressed: _exportDialog,
                    icon: const Icon(Icons.ios_share, size: 18),
                  )
                : FilledButton.icon(
                    key: const Key('export-button'),
                    onPressed: _exportDialog,
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: Text(context.tr(L10nKey.export)),
                  ),
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              // Heading semantics for screen-reader navigation:
              // the AppBar title is squeezed out by the phone
              // action row and its semantics node is dropped
              // (slice D traversal), so the project name heading
              // also lives here as a semantics-only node.
              Semantics(
                container: true,
                header: true,
                label: context.tKnown(controller.project.name),
                child: const SizedBox(width: double.infinity, height: 1),
              ),
              // In-app menu bar on tablet/desktop where there is
              // no native one (macOS uses PlatformMenuBar below).
              if (!layout.isPhone && !_nativeMenuBar) _menuBar(),
              if (controller.busy || controller.exportQueueActive)
                LinearProgressIndicator(
                  key: const Key('editor-progress'),
                  value: controller.exportQueueActive
                      ? controller.exportOverallProgress
                      : null,
                ),
              Expanded(
                child: layout.isPhone
                    ? Column(children: _editorColumn(controller))
                    : Row(
                        children: [
                          // Desktop: media-bin panel on the left,
                          // preview/timeline centre, inspector right
                          // (blueprint §6 desktop layout). Tablet:
                          // centre + tabbed side panel (tools /
                          // media / inspector).
                          if (layout.isDesktop && _showBinPanel) ...[
                            _MediaBinPanel(
                              controller: controller,
                              onImport: _importDialog,
                            ),
                            const VerticalDivider(width: 1),
                          ],
                          Expanded(
                            child: Column(children: _editorColumn(controller)),
                          ),
                          if (_showInspector) ...[
                            const VerticalDivider(width: 1),
                            if (layout.isDesktop)
                              _Inspector(
                                layout: layout,
                                controller: controller,
                                onToolTap: _toolTap,
                                onAction: _onEditorAction,
                              )
                            else
                              _SidePanel(
                                controller: controller,
                                tab: _sideTab,
                                onTabChanged: (tab) =>
                                    setState(() => _sideTab = tab),
                                onToolTap: _toolTap,
                                onAction: _onEditorAction,
                                onImport: _importDialog,
                              ),
                          ],
                        ],
                      ),
              ),
              if (controller.missingMedia.isNotEmpty ||
                  controller.changedMedia.isNotEmpty)
                MaterialBanner(
                  key: const Key('missing-media-banner'),
                  content: Text(
                    context.t(
                      '{0} media file(s) missing{1} — export is refused until relinked{2}',
                      [
                        controller.missingMedia.length,
                        controller.changedMedia.isEmpty
                            ? ''
                            : context.t(', {0} changed on disk', [
                                controller.changedMedia.length,
                              ]),
                        controller.missingMedia.isEmpty
                            ? ''
                            : context.t(': {0}', [
                                controller.missingMedia.first.label,
                              ]),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  actions: [
                    TextButton(
                      key: const Key('missing-media-relink'),
                      onPressed: _relinkDialog,
                      child: Text(context.t('Relink media')),
                    ),
                  ],
                ),
              _StatusBar(controller: controller),
            ],
          ),
          if (_osDragActive)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  key: const Key('os-drop-overlay'),
                  decoration: BoxDecoration(
                    border: Border.all(color: TcColors.matteLemon, width: 3),
                    color: TcColors.carbon900.withValues(alpha: 0.55),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    context.t(
                      'Drop media files to import them to the timeline',
                    ),
                    style: TcType.headline,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: layout.isPhone
          ? _BottomToolbar(onToolTap: _toolTap)
          : null,
    );
    final shortcuts = EditorShortcuts(
      onAction: _onEditorAction,
      child: scaffold,
    );
    // Native menus on macOS (blueprint §6); the same groups drive
    // the in-app MenuBar elsewhere.
    return _nativeMenuBar && !layout.isPhone
        ? PlatformMenuBar(menus: _platformMenus(), child: shortcuts)
        : shortcuts;
  }

  List<Widget> _editorColumn(EditorController controller) {
    final isPhone = TcBreakpoints.of(context).isPhone;
    return [
      Expanded(
        child: _PreviewStage(controller: controller, onAddMedia: _openPicker),
      ),
      // Slice 19: timeline directly under the preview. Canvas
      // ratio is in the Canvas sheet; the phone media-bin strip
      // is replaced by the picker (bin items live in its grid).
      if (controller.mediaBin.isNotEmpty &&
          !isPhone &&
          TcBreakpoints.of(context).isDesktop == false)
        _MediaBin(controller: controller),
      TimelineWidget(
        initialTimeline: controller.timeline,
        initialPlayhead: controller.playhead,
        onChanged: controller.applyTimeline,
        onSelectionChanged: controller.selectClip,
        onPlayheadChanged: controller.setPlayhead,
        initialSelectedClipId: controller.selectedClipId,
        onDuplicateClip: controller.duplicateSelectedClip,
        onRippleDeleteClip: () {
          final clip = controller.selectedClip;
          if (clip != null) controller.deleteClip(clip.id, ripple: true);
        },
        onDeleteClip: () {
          final clip = controller.selectedClip;
          if (clip != null) controller.deleteClip(clip.id);
        },
        onAddClip: controller.busy ? null : _openPicker,
        onToggleReverse: controller.toggleSelectedReverse,
        onToggleFreeze: controller.toggleSelectedFreeze,
        onAddMarker: (label) => controller.addMarkerAtPlayhead(label: label),
        onRenameMarker: controller.renameMarker,
        onDeleteMarker: controller.deleteMarker,
        onClipActions: () => showClipSheet(context, controller),
        waveformPeaksByClipId: controller.waveformPeaksByClipId,
        waveformStatusByClipId: controller.waveformStatusByClipId,
        pxPerSecond: _pxPerSecond,
        onZoomChanged: (v) => setState(() => _pxPerSecond = v),
        onDropBinAsset: (mediaId, at, trackId) =>
            controller.addBinAssetAt(mediaId, at: at, trackId: trackId),
      ),
    ];
  }
}

/// Wraps the composited stage in the whole-frame post pass
/// when the controller enabled it; otherwise the stage renders
/// unchanged (post group in the base shader, labelled).
Widget _wholeFrameWrap(EditorController controller, Widget stage) {
  final program = controller.previewWholeFrameProgram;
  if (program == null || !program.isActive) return stage;
  return TongCutWholeFramePreview(program: program, child: stage);
}

/// Base-clip preview widget (decoder texture / GPU shader /
/// still / empty state), before the outgoing-transition wrap.
Widget _basePreviewWidget(
  BuildContext context,
  EditorController controller,
  Uint8List? frame,
  VoidCallback? onAddMedia,
) {
  if (controller.previewTextureId != null) {
    return Semantics(
      label: context.t(
        'Decoder texture preview (identity graph; hardware-decoded frame)',
      ),
      child: Texture(
        key: const Key('preview-decoder-texture'),
        textureId: controller.previewTextureId!,
      ),
    );
  }
  if (controller.previewGraph != null && controller.previewImage != null) {
    return TongCutGpuPreview(
      key: const Key('preview-frame'),
      graph: controller.previewGraph!,
      sourceImage: controller.previewImage,
      cpuFrame: controller.previewCpuFrame,
      lut: controller.previewLut,
      lutsByPath: controller.previewLuts,
      backgroundImage: controller.previewBackgroundImage,
      wholeFramePost: controller.previewWholeFramePost,
      timeSeconds: controller.previewLocalSeconds,
      effects: controller.previewShaderEffects,
    );
  }
  if (frame != null) {
    return Image.memory(
      frame,
      key: const Key('preview-frame'),
      fit: BoxFit.contain,
      gaplessPlayback: true,
    );
  }
  return Center(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.video_library_outlined,
            size: 48,
            color: TcColors.textMuted,
          ),
          const SizedBox(height: TcSpacing.md),
          FilledButton.icon(
            key: const Key('add-media-button'),
            onPressed: controller.busy ? null : onAddMedia,
            style: FilledButton.styleFrom(
              minimumSize: const Size(200, 56),
              // fontFamily from theme so the
              // label does not fall back to a
              // missing family in headless
              // golden renders (slice D).
              textStyle: TextStyle(
                fontFamily: Theme.of(context).textTheme.bodyLarge?.fontFamily,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            icon: const Icon(Icons.add, size: 24),
            label: Text(context.t('Add media')),
          ),
          const SizedBox(height: TcSpacing.sm),
          TextButton.icon(
            key: const Key('empty-sample-button'),
            onPressed: controller.busy
                ? null
                : () => controller.addSampleClip(),
            icon: const Icon(Icons.science_outlined, size: 18),
            label: Text(context.t('Add sample clip')),
          ),
        ],
      ),
    ),
  );
}

/// Slice H outgoing-transition terms: squeeze shrinks the
/// outgoing frame into the centre band, zoomin magnifies it,
/// fadegrays desaturates it to channel-average grey — all
/// measured from FFmpeg xfade coordinate/colour frames
/// (tongcut_motion xfadePreviewAt). Applied to the base
/// layer only; incoming/overlay layers composite above, as
/// export xfade sits in the base segment.
Widget _outgoingTransitionWrap(EditorController controller, Widget base) {
  final active = controller.transitionAtPlayhead;
  if (active == null || controller.previewTransitionFrame == null) {
    return base;
  }
  final primitive = transitionPrimitiveFor(
    kind: active.instance.kind.name,
    direction: active.instance.direction.name,
    xfadeOverride: active.instance.xfadeOverride,
    fadeThrough: active.instance.fadeThrough.name,
  );
  if (primitive == null) return base;
  final sample = motion.xfadePreviewAt(primitive, active.progress, 0.5, 0.5);
  var child = base;
  if (sample.outgoingDesaturationFactor < 0.999) {
    child = ColorFiltered(
      colorFilter: ColorFilter.matrix(
        averageDesaturationMatrix(sample.outgoingDesaturationFactor),
      ),
      child: child,
    );
  }
  if (sample.outgoingScaleX != 1 || sample.outgoingScaleY != 1) {
    child = Transform.scale(
      scaleX: sample.outgoingScaleX,
      scaleY: sample.outgoingScaleY,
      child: child,
    );
  }
  return child;
}

/// FFmpeg fadegrays desaturates toward the channel average
/// (slice H measured: all primaries grey to 85), not luma.
List<double> averageDesaturationMatrix(double f) {
  final off = (1 - f) / 3;
  final diag = f + off;
  return [
    diag,
    off,
    off,
    0,
    0,
    off,
    diag,
    off,
    0,
    0,
    off,
    off,
    diag,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// The xfade primitive a transition previews as, or null for
/// spin (no xfade equivalent; labelled approximation).
String? transitionPrimitiveFor({
  required String kind,
  required String direction,
  String? xfadeOverride,
  String fadeThrough = 'none',
}) {
  if (xfadeOverride != null) return xfadeOverride;
  return switch (kind) {
    'fade' when fadeThrough == 'black' => 'fadeblack',
    'fade' when fadeThrough == 'white' => 'fadewhite',
    'fade' => 'fade',
    'dissolve' => 'dissolve',
    'slide' => 'slide$direction',
    'wipe' => 'wipe$direction',
    'zoom' => 'zoomin',
    'blur' => 'hblur',
    _ => null,
  };
}

class _PreviewStage extends StatelessWidget {
  const _PreviewStage({required this.controller, this.onAddMedia});
  final EditorController controller;

  /// Opens the media picker (empty-state big Add button).
  final VoidCallback? onAddMedia;

  @override
  Widget build(BuildContext context) {
    final canvas = controller.project.canvas;
    final frame = controller.previewFrame;
    final descriptor = controller.previewDescriptor;
    final clip = controller.clipAtPlayhead;
    return Container(
      key: const Key('preview-stage'),
      color: TcColors.carbon900,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(TcSpacing.md),
      child: AspectRatio(
        aspectRatio: canvas.aspectRatio,
        child: Container(
          decoration: BoxDecoration(
            color: TcColors.carbon700,
            borderRadius: BorderRadius.circular(TcRadius.md),
            border: Border.all(color: TcColors.carbon500),
          ),
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              fit: StackFit.expand,
              children: [
                // Whole-frame post pass (slice 9): range/
                // adjustment effects over base + transition +
                // overlay/text, as export. Labels/outlines/
                // controls stay outside the pass (not graded).
                Positioned.fill(
                  child: _wholeFrameWrap(
                    controller,
                    Stack(
                      fit: StackFit.expand,
                      children: [
                        _outgoingTransitionWrap(
                          controller,
                          _basePreviewWidget(
                            context,
                            controller,
                            frame,
                            onAddMedia,
                          ),
                        ),
                        // Transition blend: incoming frame over the
                        // outgoing one at the xfade progress export
                        // encodes, with the measured xfade alpha
                        // geometry for every pack primitive (slice A
                        // mask model); pixelize/slice/distance/blur
                        // approximations labelled in the Edit sheet.
                        if (controller.transitionAtPlayhead case final active?)
                          if (controller.previewTransitionFrame != null)
                            Positioned.fill(
                              child: TransitionBlendPreview(
                                key: const Key('preview-transition'),
                                frame: controller.previewTransitionFrame!,
                                kind: active.instance.kind.name,
                                direction: active.instance.direction.name,
                                progress: active.progress,
                                xfadeOverride: active.instance.xfadeOverride,
                                fadeThrough: active.instance.fadeThrough.name,
                              ),
                            ),
                        // L1: text/caption/sticker clips at the playhead drawn
                        // over the frame at their export position/size/font,
                        // so the preview shows the same layers export burns in.
                        for (final overlay in _overlayClipsAt(controller))
                          _overlayPositioned(controller, overlay, constraints),
                      ],
                    ),
                  ),
                ),
                // Blend/PiP/stabilize outline for active layers at
                // export geometry. Base-clip mask/chroma apply in
                // the shader frame itself (despill: labelled
                // FFmpeg graph still), so they need no outline;
                // the outline + label cover what export applies
                // beyond the shader frame.
                for (final fxClip in _trackEffectClipsAt(controller))
                  _trackEffectsOutline(
                    context,
                    controller,
                    fxClip,
                    constraints,
                  ),
                if (!controller.previewWholeFramePost &&
                    (controller.previewShaderEffects.rangeBlurSigma > 0 ||
                        controller.previewShaderEffects.rangePreset != null ||
                        controller.previewShaderEffects.rangeDenoise ||
                        controller
                            .previewShaderEffects
                            .adjustmentLayers
                            .isNotEmpty))
                  Positioned(
                    left: TcSpacing.sm,
                    bottom: 72,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Color(0xD9000000)),
                      child: Padding(
                        padding: EdgeInsets.all(TcSpacing.xs),
                        child: Text(
                          context.t(
                            'Range/adjustment preview over base frame only on this backend; export applies over whole frame incl. overlay/text',
                          ),
                          key: Key('preview-post-base-only'),
                          style: TcType.caption,
                        ),
                      ),
                    ),
                  ),
                if (controller.previewFrameSource != null)
                  Positioned(
                    left: TcSpacing.sm,
                    top: TcSpacing.sm,
                    right: TcSpacing.sm,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: TcColors.carbon900.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(TcRadius.sm),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(TcSpacing.xs),
                          child: Text(
                            controller.previewFrameSource!.reason,
                            key: const Key('preview-frame-source'),
                            style: TcType.bodySecondary,
                            maxLines: 6,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (clip != null)
                  Positioned(
                    left: TcSpacing.sm,
                    right: TcSpacing.sm,
                    bottom: TcSpacing.sm,
                    child: Row(
                      children: [
                        IconButton.filled(
                          key: const Key('play-button'),
                          icon: Icon(
                            controller.playing ? Icons.pause : Icons.play_arrow,
                          ),
                          tooltip: controller.playing
                              ? context.tr(L10nKey.pause)
                              : context.tr(L10nKey.play),
                          onPressed: controller.togglePlay,
                        ),
                        const SizedBox(width: TcSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${clip.label} · '
                                '${formatTimelineTime(controller.playhead)}'
                                '${descriptor == null ? '' : ' · preview ${descriptor.target} · graph ${descriptor.graphHash}'}'
                                '${controller.previewLayers.length <= 1 ? '' : ' · layers: ${controller.previewLayers.map((l) => l.detail.isEmpty ? l.kind : '${l.kind}(${l.detail})').join('+')}'}',
                                key: const Key('preview-info'),
                                style: TcType.caption,
                                overflow: TextOverflow.ellipsis,
                              ),
                              // M1: preview-audio state, honestly
                              // (rendering/playing/silent/unavailable).
                              Text(
                                controller.previewAudioStatus,
                                key: const Key('preview-audio-status'),
                                style: TcType.caption,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Effect labels the preview outline still needs for [clip]:
/// everything except base-clip mask/chroma, which the shader
/// frame applies itself (despill via the labelled graph still).
List<String> _outlineLabels(EditorController controller, core.Clip clip) {
  final labels = trackEffectsForClipOrIdentity(clip).describe();
  final attach = motionAttachForClipOrNull(clip);
  if (attach != null) labels.add('track-${attach.mode.name}');
  final anim = layerAnimationForClipOrNone(clip);
  if (anim.isActive && clip.id != controller.clipAtPlayhead?.id) {
    labels.add('anim:${describeLayerAnimation(anim)}');
  }
  if (clip.id == controller.clipAtPlayhead?.id) {
    // Base linear/circle/rect mask + chroma apply in the shader
    // frame; polygon/brush masks preview via the labelled graph
    // still, so their label stays.
    labels.removeWhere(
      (label) =>
          label == 'chroma' ||
          label == 'mask-linear' ||
          label == 'mask-circle' ||
          label == 'mask-rect',
    );
  }
  return labels;
}

/// Video/overlay clips at the playhead carrying track effects
/// the shader frame does not itself apply, in paint order (base
/// first), hidden tracks excluded.
List<core.Clip> _trackEffectClipsAt(EditorController controller) => [
  for (final track in controller.timeline.tracks)
    if (!track.hidden &&
        (track.type == core.TrackType.video ||
            track.type == core.TrackType.overlay ||
            track.type == core.TrackType.text ||
            (track.type == core.TrackType.sticker)))
      if (track.clipAt(controller.playhead) case final clip?)
        if (_outlineLabels(controller, clip).isNotEmpty) clip,
];

/// Outline + label for one clip's track effects at the geometry
/// export uses: the PiP box when placed, else the full frame
/// (mask shape hinted by corner radius). Export-applied, labelled.
Widget _trackEffectsOutline(
  BuildContext context,
  EditorController controller,
  core.Clip clip,
  BoxConstraints constraints,
) {
  final fx = trackEffectsForClipOrIdentity(clip);
  final pip = fx.pip;
  final attach = motionAttachForClipOrNull(clip);
  final attachPose = attach?.evaluateAt(controller.playhead);
  final width = pip == null
      ? (attachPose == null
            ? constraints.maxWidth - 12
            : constraints.maxWidth * 0.3 * attachPose.scale)
      : pip.widthFraction * constraints.maxWidth;
  final height = pip == null
      ? (attachPose == null
            ? constraints.maxHeight - 12
            : constraints.maxHeight * 0.3 * attachPose.scale)
      : (pip.heightFraction ?? pip.widthFraction * 9 / 16) *
            constraints.maxHeight;
  final left = pip != null
      ? pip.x * constraints.maxWidth
      : attachPose == null
      ? 6.0
      : attachPose.centreX * constraints.maxWidth - width / 2;
  final top = pip != null
      ? pip.y * constraints.maxHeight
      : attachPose == null
      ? 6.0
      : attachPose.centreY * constraints.maxHeight - height / 2;
  final maskType = fx.mask?.toJson()['type'];
  return Positioned(
    left: left,
    top: top,
    width: width.clamp(24, constraints.maxWidth).toDouble(),
    height: height.clamp(24, constraints.maxHeight).toDouble(),
    child: IgnorePointer(
      child: Container(
        key: Key('preview-fx-${clip.id}'),
        decoration: BoxDecoration(
          border: Border.all(color: TcColors.matteLemon, width: 2),
          borderRadius: BorderRadius.circular(
            maskType == 'circle'
                ? 999
                : maskType == 'rect'
                ? 16
                : 4,
          ),
        ),
        alignment: Alignment.topLeft,
        child: Container(
          color: TcColors.carbon900,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Text(
            context.t('{0} · export', [
              _outlineLabels(controller, clip).join(' + '),
            ]),
            style: TcType.caption.copyWith(color: TcColors.matteLemon),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    ),
  );
}

/// Text/caption/sticker clips active at the playhead, in track
/// (paint) order, hidden tracks excluded — the same layers the
/// export planner composites at that instant.
List<core.Clip> _overlayClipsAt(EditorController controller) => [
  for (final track in controller.timeline.tracks)
    if (!track.hidden &&
        (track.type == core.TrackType.text ||
            track.type == core.TrackType.caption ||
            track.type == core.TrackType.sticker))
      if (track.clipAt(controller.playhead) case final clip?)
        if ((clip.text ?? '').trim().isNotEmpty ||
            clip.properties['stickerShapeId'] is String ||
            clip.properties['stickerAnimId'] is String)
          clip,
];

double _overlayNum(core.Clip clip, String key, double fallback) {
  final value = clip.properties[key];
  return value is num ? value.toDouble() : fallback;
}

/// One preview overlay (text/caption/sticker) at the same anchor,
/// size, colour, box and bundled font export burns in. N4c caption
/// styles add alignment (left/centre/right), vertical position
/// (top/centre/bottom), box colour and stroke/shadow; clips without
/// those properties keep the legacy top-left anchor.
Widget _overlayPositioned(
  EditorController controller,
  core.Clip overlay,
  BoxConstraints constraints,
) {
  // Own SVG shape / animated sticker: paint the bundled artwork
  // at the same anchor/size export overlays its rasterised PNG /
  // frame sequence. Animated stickers paint the shared
  // frame-at-time evaluation at the playhead instant, so scrubbing
  // and playing show exactly the frame export encodes there.
  final shapeId = overlay.properties['stickerShapeId'];
  final animId = overlay.properties['stickerAnimId'];
  if (shapeId is String || animId is String) {
    final attach = motionAttachForClipOrNull(overlay);
    final attachPose = attach?.evaluateAt(controller.playhead);
    final side =
        _overlayNum(overlay, 'stickerSizeFraction', 0.27) *
        constraints.maxHeight *
        ((attach?.followScale ?? false) ? attachPose!.scale : 1);
    // Layer animation transform, same formulas export emits.
    final layerAnim = evaluateLayerAnimation(
      layerAnimationForClipOrNone(overlay),
      overlay.duration,
      controller.playhead - overlay.start,
    );
    return Positioned(
      left:
          (attachPose == null
              ? _overlayNum(overlay, 'textX', 0.35) * constraints.maxWidth
              : attachPose.centreX * constraints.maxWidth - side / 2) +
          layerAnim.dx * constraints.maxWidth,
      top:
          (attachPose == null
              ? _overlayNum(overlay, 'textY', 0.3) * constraints.maxHeight
              : attachPose.centreY * constraints.maxHeight - side / 2) +
          layerAnim.dy * constraints.maxHeight,
      width: side,
      height: side,
      child: IgnorePointer(
        child: Opacity(
          opacity: layerAnim.opacity,
          child: Transform.rotate(
            angle:
                layerAnim.rotationDeg * 3.141592653589793 / 180 +
                ((attach?.followRotation ?? false)
                    ? attachPose!.rotationRad
                    : 0),
            child: Transform.scale(
              scale: layerAnim.scale,
              child: animId is String
                  ? AnimatedStickerWidget(
                      key: Key('preview-anim-sticker-${overlay.id}'),
                      stickerId: animId,
                      localTime: controller.playhead - overlay.start,
                      loopMode: AnimStickerLoopMode.tryParse(
                        overlay.properties['stickerAnimLoop'],
                      ),
                    )
                  : SvgStickerWidget(
                      key: Key('preview-shape-sticker-${overlay.id}'),
                      stickerId: shapeId as String,
                    ),
            ),
          ),
        ),
      ),
    );
  }
  final align = overlay.properties['captionAlign'];
  final position = overlay.properties['captionPosition'];
  final marginX =
      _overlayNum(overlay, 'captionMarginXFraction', 0.03) *
      constraints.maxWidth;
  final marginY =
      _overlayNum(overlay, 'captionMarginYFraction', 0.05) *
      constraints.maxHeight;
  final attach = motionAttachForClipOrNull(overlay);
  final attachPose = attach?.evaluateAt(controller.playhead);
  final fontSize =
      _overlayNum(overlay, 'fontSizeFraction', 0.05) *
      constraints.maxHeight *
      ((attach?.followScale ?? false) ? attachPose!.scale : 1);
  // Per-property decoration (stroke/shadow/glow/background): the
  // same stored model export burns in (text_decoration.dart),
  // including legacy caption-preset keys.
  final decoration = textDecorationForClipOrNone(overlay);
  final strokeWidth = decoration.strokeEnabled
      ? decoration.strokeWidthFraction * constraints.maxHeight
      : 0.0;
  final shadowX = decoration.shadowEnabled
      ? decoration.shadowXFraction * constraints.maxHeight
      : 0.0;
  final shadowY = decoration.shadowEnabled
      ? decoration.shadowYFraction * constraints.maxHeight
      : 0.0;
  final glowRadius = decoration.glowEnabled
      ? decoration.glowRadiusFraction * constraints.maxHeight
      : 0.0;
  final textAlign = switch (align) {
    'center' || 'justify' => TextAlign.center,
    'right' => TextAlign.right,
    _ => TextAlign.left,
  };
  final alignment = switch ((align, position)) {
    ('center' || 'justify', 'top') => Alignment.topCenter,
    ('center' || 'justify', 'center') => Alignment.center,
    ('center' || 'justify', _) => Alignment.bottomCenter,
    ('right', 'top') => Alignment.topRight,
    ('right', 'center') => Alignment.centerRight,
    ('right', _) => Alignment.bottomRight,
    (_, 'top') => Alignment.topLeft,
    (_, 'center') => Alignment.centerLeft,
    _ => Alignment.bottomLeft,
  };
  final styled = align != null || position != null;
  // Text animation + lyrics: evaluate the same formulas export
  // emits as drawtext expressions/segments, at the playhead.
  final animSet = textAnimationForClipOrNone(overlay);
  final track = controller.trackOfClip(overlay.id);
  final lyrics = track?.type == core.TrackType.caption
      ? lyricsForClipOrNull(overlay)
      : null;
  final lyricsOn = lyrics != null && lyrics.enabled;
  final localTime = controller.playhead - overlay.start;
  final frame = textanim.evaluateTextAnimation(
    animSet,
    clipDuration: overlay.duration,
    localTime: localTime,
    text: overlay.text ?? overlay.label,
  );
  final layerAnim = evaluateLayerAnimation(
    layerAnimationForClipOrNone(overlay),
    overlay.duration,
    localTime,
  );
  final baseColor = Color(
    _overlayNum(overlay, 'textColorArgb', 0xFFFFFFFF).toInt(),
  );
  TextStyle styleFor(Color color) => TextStyle(
    fontSize: fontSize,
    height:
        1.2 +
        _overlayNum(overlay, 'captionLineSpacingFraction', 0) *
            constraints.maxHeight /
            (fontSize == 0 ? 1 : fontSize),
    color: color,
    fontWeight: overlay.properties['fontBold'] == true
        ? FontWeight.w700
        : FontWeight.w400,
    fontFamily: fontForText(
      overlay.text ?? overlay.label,
      fontId: overlay.properties['fontId'] as String?,
      bold: overlay.properties['fontBold'] == true,
    ).family,
    fontFamilyFallback: const [
      'Noto Sans Gurmukhi',
      'Noto Sans Devanagari',
      'Noto Sans',
    ],
    shadows: [
      if (glowRadius > 0)
        // Glow: blurred shadows of the stored radius/colour/
        // opacity; export builds the same halo from layered
        // wide-border drawtext passes (drawtext has no blur).
        for (var i = 0; i < 3; i++)
          Shadow(
            blurRadius: glowRadius,
            color: Color(decoration.glowColorArgb),
          ),
      if (strokeWidth > 0)
        // Preview approximation of the export drawtext
        // border: offset shadows in the stroke colour.
        for (final offset in [
          Offset(strokeWidth, 0),
          Offset(-strokeWidth, 0),
          Offset(0, strokeWidth),
          Offset(0, -strokeWidth),
          Offset(strokeWidth * 0.7071, strokeWidth * 0.7071),
          Offset(-strokeWidth * 0.7071, strokeWidth * 0.7071),
          Offset(strokeWidth * 0.7071, -strokeWidth * 0.7071),
          Offset(-strokeWidth * 0.7071, -strokeWidth * 0.7071),
        ])
          Shadow(offset: offset, color: Color(decoration.strokeColorArgb)),
      if (shadowX != 0 || shadowY != 0)
        Shadow(
          offset: Offset(shadowX, shadowY),
          color: Color(decoration.shadowColorArgb),
        ),
    ],
  );

  final Widget content;
  if (lyricsOn && track != null) {
    final neighbours = captionNeighbours(track, overlay);
    final rendered = textanim.lyricsLinesFor(
      settings: lyrics,
      currentText: overlay.text ?? overlay.label,
      previousText: neighbours.previous,
      nextText: neighbours.next,
      clipDuration: overlay.duration,
      localTime: localTime,
    );
    final currentIndex = rendered.indexWhere((l) => l.highlighted);
    final lineHeightPx = fontSize * 1.2;
    // Keep the highlighted line on the caption anchor (export draws
    // it there, neighbours offset by one line gap).
    final anchorShift = switch (position) {
      'top' => -currentIndex * lineHeightPx,
      'center' => ((rendered.length - 1) / 2 - currentIndex) * lineHeightPx,
      _ => (rendered.length - 1 - currentIndex) * lineHeightPx,
    };
    content = Transform.translate(
      offset: Offset(0, anchorShift),
      child: Column(
        key: Key('preview-lyrics-${overlay.id}'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: switch (align) {
          'center' || 'justify' => CrossAxisAlignment.center,
          'right' => CrossAxisAlignment.end,
          _ => CrossAxisAlignment.start,
        },
        children: [
          for (final line in rendered)
            Text(
              line.text,
              key: Key('preview-lyrics-${line.role.name}-${overlay.id}'),
              textAlign: textAlign,
              style: styleFor(
                line.highlighted
                    ? Color(lyrics.highlightColor.argb)
                    : baseColor.withValues(alpha: lyrics.dimOpacity),
              ),
            ),
        ],
      ),
    );
  } else {
    final fullText = overlay.text ?? overlay.label;
    final displayText = frame.visibleClusters == null
        ? fullText
        : textanim.textClusterPrefix(fullText, frame.visibleClusters!);
    content = Text(
      displayText,
      textAlign: textAlign,
      style: styleFor(baseColor),
    );
  }

  final scaleAlignment = Alignment(
    switch (align) {
      'center' || 'justify' => 0.0,
      'right' => 1.0,
      _ => -1.0,
    },
    switch (position) {
      'center' => 0.0,
      'bottom' => 1.0,
      _ => -1.0,
    },
  );
  return Positioned(
    left: attachPose != null
        ? 0
        : styled
        ? marginX
        : _overlayNum(overlay, 'textX', 0.05) * constraints.maxWidth,
    right: attachPose != null ? 0 : (styled ? marginX : TcSpacing.sm),
    top: attachPose != null
        ? attachPose.centreY * constraints.maxHeight - fontSize * 0.6
        : styled
        ? switch (position) {
            'bottom' => null,
            'center' => 0.0,
            _ => marginY,
          }
        : _overlayNum(overlay, 'textY', 0.85) * constraints.maxHeight,
    bottom: attachPose != null
        ? null
        : styled
        ? switch (position) {
            'bottom' => marginY,
            'center' => 0.0,
            _ => null,
          }
        : null,
    child: Align(
      alignment: attachPose != null
          ? Alignment(attachPose.centreX * 2 - 1, 0)
          : styled
          ? alignment
          : Alignment.centerLeft,
      child: Transform.translate(
        offset: Offset(
          frame.offsetXFraction * constraints.maxHeight +
              layerAnim.dx * constraints.maxWidth,
          frame.offsetYFraction * constraints.maxHeight +
              layerAnim.dy * constraints.maxHeight,
        ),
        child: Opacity(
          opacity: (frame.opacity * layerAnim.opacity).clamp(0.0, 1.0),
          child: Transform.scale(
            scale: frame.scale * layerAnim.scale,
            alignment: scaleAlignment,
            child: Container(
              key: Key('preview-overlay-${overlay.id}'),
              // Background box: stored padding scales with canvas
              // height like export's boxborderw; unset keeps the
              // legacy 8x4 padding.
              padding: decoration.backgroundEnabled
                  ? decoration.backgroundPaddingFraction == null
                        ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
                        : EdgeInsets.all(
                            decoration.backgroundPaddingFraction! *
                                constraints.maxHeight,
                          )
                  : EdgeInsets.zero,
              color: decoration.backgroundEnabled
                  ? Color(decoration.backgroundColorArgb)
                  : null,
              child: content,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Imported media bin strip (phone/tablet); tapping an item adds
/// another clip of it, long-press-dragging drops it on a timeline
/// lane at the drop point (slice 8).
class _MediaBin extends StatelessWidget {
  const _MediaBin({required this.controller});
  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const Key('media-bin'),
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: TcSpacing.md),
        itemCount: controller.mediaBin.length,
        separatorBuilder: (_, _) => const SizedBox(width: TcSpacing.xs),
        itemBuilder: (context, i) {
          final asset = controller.mediaBin[i];
          final chip = ActionChip(
            key: Key('bin-${asset.id}'),
            avatar: Icon(
              asset.kind.name == 'audio'
                  ? Icons.audiotrack_outlined
                  : Icons.movie_outlined,
              size: 16,
            ),
            label: Text(context.tKnown(asset.displayName)),
            onPressed: () => controller.addBinAssetToTimeline(asset.id),
          );
          return LongPressDraggable<BinDragData>(
            data: BinDragData(asset.id),
            // Drop offset = pointer, so the lane/time computed
            // from it is where the user actually let go.
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: Material(
              color: Colors.transparent,
              child: Chip(
                avatar: const Icon(Icons.movie_outlined, size: 16),
                label: Text(context.tKnown(asset.displayName)),
              ),
            ),
            child: chip,
          );
        },
      ),
    );
  }
}

/// Desktop media-bin panel / tablet Media tab (slice 8): every
/// imported asset with kind + duration, tap/long-press-drag to
/// the timeline, add-at-end and replace-selected actions, and the
/// honest empty state naming drag-drop import.
class _MediaBinPanel extends StatelessWidget {
  const _MediaBinPanel({
    required this.controller,
    required this.onImport,
    this.panelKey = const Key('media-bin-panel'),
  });

  final EditorController controller;
  final VoidCallback onImport;
  final Key panelKey;

  @override
  Widget build(BuildContext context) {
    final bin = controller.mediaBin;
    return SizedBox(
      key: panelKey,
      width: 260,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TcSpacing.md,
              TcSpacing.md,
              TcSpacing.md,
              TcSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(context.t('Media bin'), style: TcType.headline),
                ),
                IconButton(
                  key: const Key('bin-panel-import'),
                  icon: const Icon(Icons.file_open_outlined),
                  tooltip: context.t('Import media'),
                  onPressed: controller.busy ? null : onImport,
                ),
              ],
            ),
          ),
          if (bin.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: TcSpacing.md),
              child: Text(
                context.t(
                  'No media yet. Drag files from your file manager onto the editor, or import — dropped files are probed and validated like picked ones.',
                ),
                key: Key('bin-panel-empty'),
                style: TcType.bodySecondary,
              ),
            )
          else
            Expanded(
              child: ListView.builder(
                key: const Key('media-bin'),
                padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
                itemCount: bin.length,
                itemBuilder: (context, i) {
                  final asset = bin[i];
                  final tile = ListTile(
                    key: Key('bin-panel-${asset.id}'),
                    dense: true,
                    leading: Icon(
                      asset.kind.name == 'audio'
                          ? Icons.audiotrack_outlined
                          : asset.kind.name == 'image'
                          ? Icons.image_outlined
                          : Icons.movie_outlined,
                      color: TcColors.matteLemon,
                    ),
                    title: Text(
                      asset.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      context.t('{0}{1} · drag to timeline', [
                        asset.kind.name,
                        asset.duration == null
                            ? ''
                            : context.t(' · {0}', [
                                formatTimelineTime(asset.duration!),
                              ]),
                      ]),
                      style: TcType.caption,
                    ),
                    trailing: PopupMenuButton<String>(
                      key: Key('bin-panel-menu-${asset.id}'),
                      tooltip: context.t('Media actions'),
                      onSelected: (value) {
                        if (value == 'add') {
                          controller.addBinAssetToTimeline(asset.id);
                        } else if (value == 'replace') {
                          controller.replaceSelectedClipMedia(asset.id);
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'add',
                          child: Text(context.t('Add to timeline end')),
                        ),
                        PopupMenuItem(
                          value: 'replace',
                          enabled: controller.selectedClip != null,
                          child: Text(context.t('Replace selected clip media')),
                        ),
                      ],
                    ),
                    onTap: () => controller.addBinAssetToTimeline(asset.id),
                  );
                  return LongPressDraggable<BinDragData>(
                    data: BinDragData(asset.id),
                    dragAnchorStrategy: pointerDragAnchorStrategy,
                    feedback: Material(
                      color: Colors.transparent,
                      child: Chip(
                        avatar: const Icon(Icons.movie_outlined, size: 16),
                        label: Text(context.tKnown(asset.displayName)),
                      ),
                    ),
                    child: tile,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller});
  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final job = controller.activeJob;
    final exporting = job != null && job.state == ExportJobState.running;
    final paused = job != null && job.state == ExportJobState.paused;
    return Container(
      color: TcColors.carbon700,
      padding: const EdgeInsets.symmetric(
        horizontal: TcSpacing.md,
        vertical: TcSpacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  [
                    context.tStrict(controller.status),
                    ...controller.warnings.map(context.tStrict),
                  ].join(' '),
                  key: const Key('editor-status'),
                  style: TcType.caption,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
                if (controller.proxyStatusLine != null)
                  Text(
                    context.tStrict(controller.proxyStatusLine!),
                    key: const Key('proxy-status'),
                    style: TcType.caption,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                  ),
                if (controller.proxyGenerating)
                  LinearProgressIndicator(
                    key: const Key('proxy-progress'),
                    value: controller.proxyProgress,
                  ),
              ],
            ),
          ),
          if (controller.proxyGenerating)
            TextButton(
              key: const Key('proxy-cancel'),
              onPressed: controller.cancelProxyGeneration,
              child: Text(context.t('Cancel proxy')),
            ),
          if (exporting && controller.runningExportPauseSupported)
            TextButton(
              key: const Key('export-pause'),
              onPressed: () => controller.pauseExportJob(job.id),
              child: Text(
                context.t('Pause {0}%', [(job.progress * 100).round()]),
              ),
            ),
          if (paused)
            TextButton(
              key: const Key('export-resume'),
              onPressed: () => controller.resumeExportJob(job.id),
              child: Text(context.t('Resume export')),
            ),
          if (exporting || paused)
            TextButton(
              key: const Key('export-cancel'),
              onPressed: controller.cancelExport,
              child: Text(
                context.t('Cancel export {0}%', [(job.progress * 100).round()]),
              ),
            ),
          if (controller.exportQueueActive)
            TextButton(
              key: const Key('export-queue-open'),
              onPressed: () => showExportQueuePanel(context, controller),
              child: Text(context.t('Queue')),
            ),
        ],
      ),
    );
  }
}

/// Phone: bottom tool strip (own icons/labels).
class _BottomToolbar extends StatelessWidget {
  const _BottomToolbar({required this.onToolTap});
  final void Function(_Tool) onToolTap;

  @override
  Widget build(BuildContext context) {
    // Large text: grow the strip instead of clipping labels.
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Container(
      key: const Key('bottom-toolbar'),
      color: TcColors.carbon700,
      child: SafeArea(
        child: SizedBox(
          height: 64 + (textScale - 1).clamp(0, 1) * 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
            itemCount: _tools.length,
            separatorBuilder: (_, _) => const SizedBox(width: TcSpacing.xs),
            itemBuilder: (context, i) {
              final tool = _tools[i];
              return InkWell(
                key: Key('tool-${tool.id}'),
                borderRadius: BorderRadius.circular(TcRadius.md),
                onTap: () => onToolTap(tool),
                child: SizedBox(
                  width: 58 * textScale.clamp(1, 1.5),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(tool.icon, size: 26, color: TcColors.textPrimary),
                      const SizedBox(height: 2),
                      Text(
                        tool.localizedLabel(context),
                        style: TcType.caption.copyWith(
                          fontSize: 11,
                          color: TcColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// One menu entry shared by native + in-app menus.
class _MenuEntry {
  const _MenuEntry({
    required this.label,
    this.action,
    this.onPressed,
    this.enabled = true,
  });
  final String label;
  final EditorActionId? action;
  final VoidCallback? onPressed;
  final bool enabled;
}

class _MenuGroup {
  const _MenuGroup(this.label, this.entries);
  final String label;
  final List<_MenuEntry> entries;
}

class _ToolsList extends StatelessWidget {
  const _ToolsList({required this.onToolTap});
  final void Function(_Tool) onToolTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.t('Tools'), style: TcType.headline),
        const SizedBox(height: TcSpacing.sm),
        for (final tool in _tools)
          ListTile(
            dense: true,
            leading: Icon(tool.icon, color: TcColors.matteLemon),
            title: Text(tool.localizedLabel(context)),
            trailing: tool.slice == null
                ? null
                : Text(tool.slice!, style: TcType.caption),
            onTap: () => onToolTap(tool),
          ),
      ],
    );
  }
}

/// Editable selected-clip properties (slice 8 inspector): the
/// same undoable controller setters the sheets use, plus clip
/// actions. Sliders commit on release so one drag = one undo step.
class _InspectorProperties extends StatelessWidget {
  const _InspectorProperties({
    required this.controller,
    required this.onAction,
  });

  final EditorController controller;
  final void Function(EditorActionId id) onAction;

  @override
  Widget build(BuildContext context) {
    final clip = controller.selectedClip;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.t('Properties'), style: TcType.title),
        const SizedBox(height: TcSpacing.xs),
        if (clip == null)
          Text(
            context.t('Select a clip on the timeline.'),
            style: TcType.bodySecondary,
          )
        else ...[
          Text(context.tKnown(clip.label), style: TcType.bodySecondary),
          Text(
            context.t('{0} – {1} · speed {2}x{3}{4}{5}{6}{7}{8}{9}', [
              formatTimelineTime(clip.start),
              formatTimelineTime(clip.end),
              clip.speed,
              clip.properties['filter'] == null
                  ? ''
                  : context.t(' · filter {0}', [clip.properties['filter']]),
              clip.properties['blurSigma'] == null
                  ? ''
                  : context.t(' · blur {0}', [clip.properties['blurSigma']]),
              clip.properties['denoise'] == null
                  ? ''
                  : context.t(' · denoise {0}', [clip.properties['denoise']]),
              controller.selectedBeauty.isIdentity
                  ? ''
                  : context.t(' · beauty {0} effects', [
                      controller.selectedBeauty.activeParameters.length,
                    ]),
              clip.keyframeTracks.isEmpty
                  ? ''
                  : context.t(' · keyframes {0}', [
                      clip.keyframeTracks.values.fold<int>(
                        0,
                        (sum, t) => sum + t.keyframes.length,
                      ),
                    ]),
              controller.selectedSpeedCurve == null
                  ? ''
                  : context.t(' · speed curve'),
              controller.selectedTransition == null
                  ? ''
                  : context.t(' · transition {0}s', [
                      controller.selectedTransition!.durationSeconds,
                    ]),
            ]),
            style: TcType.caption,
          ),
          const SizedBox(height: TcSpacing.sm),
          Text(
            context.t('Volume {0}x', [
              (clip.baseValues[core.KeyframeProperty.volume] ?? 1)
                  .toStringAsFixed(2),
            ]),
            style: TcType.label,
          ),
          Slider(
            key: const Key('inspector-volume'),
            min: 0,
            max: 2,
            value: (clip.baseValues[core.KeyframeProperty.volume] ?? 1)
                .clamp(0.0, 2.0)
                .toDouble(),
            onChanged: (_) {},
            onChangeEnd: controller.setSelectedVolume,
          ),
          Text(
            context.t('Opacity {0}%', [
              ((clip.baseValues[core.KeyframeProperty.opacity] ?? 1) * 100)
                  .round(),
            ]),
            style: TcType.label,
          ),
          Slider(
            key: const Key('inspector-opacity'),
            min: 0,
            max: 1,
            value: (clip.baseValues[core.KeyframeProperty.opacity] ?? 1)
                .clamp(0.0, 1.0)
                .toDouble(),
            onChanged: (_) {},
            onChangeEnd: (v) => controller.setSelectedBaseValue(
              core.KeyframeProperty.opacity,
              v,
            ),
          ),
          Wrap(
            spacing: TcSpacing.xs,
            runSpacing: TcSpacing.xs,
            children: [
              OutlinedButton.icon(
                key: const Key('inspector-split'),
                onPressed: () => onAction(EditorActionId.split),
                icon: const Icon(Icons.content_cut, size: 15),
                label: Text(context.t('Split')),
              ),
              OutlinedButton.icon(
                key: const Key('inspector-duplicate'),
                onPressed: () => onAction(EditorActionId.duplicate),
                icon: const Icon(Icons.content_copy, size: 15),
                label: Text(context.t('Duplicate')),
              ),
              OutlinedButton.icon(
                key: const Key('inspector-delete'),
                onPressed: () => onAction(EditorActionId.deleteClip),
                icon: const Icon(Icons.delete_outline, size: 15),
                label: Text(context.t('Delete')),
              ),
              OutlinedButton.icon(
                key: const Key('inspector-ripple-delete'),
                onPressed: () => onAction(EditorActionId.rippleDelete),
                icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                label: Text(context.t('Ripple delete')),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Desktop: side inspector with tools + selected-clip properties.
class _Inspector extends StatelessWidget {
  const _Inspector({
    required this.layout,
    required this.controller,
    required this.onToolTap,
    required this.onAction,
  });
  final TcLayout layout;
  final EditorController controller;
  final void Function(_Tool) onToolTap;
  final void Function(EditorActionId id) onAction;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const Key('side-inspector'),
      width: layout.isDesktop ? 300 : 240,
      child: ListView(
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          _ToolsList(onToolTap: onToolTap),
          const Divider(),
          _InspectorProperties(controller: controller, onAction: onAction),
        ],
      ),
    );
  }
}

/// Tablet: tabbed side panel — Tools / Media bin / Inspector —
/// so side panels fit the narrower layout (blueprint §6).
class _SidePanel extends StatelessWidget {
  const _SidePanel({
    required this.controller,
    required this.tab,
    required this.onTabChanged,
    required this.onToolTap,
    required this.onAction,
    required this.onImport,
  });

  final EditorController controller;
  final String tab;
  final ValueChanged<String> onTabChanged;
  final void Function(_Tool) onToolTap;
  final void Function(EditorActionId id) onAction;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const Key('side-inspector'),
      width: 260,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(TcSpacing.sm),
            child: SegmentedButton<String>(
              key: const Key('side-panel-tabs'),
              segments: [
                ButtonSegment(value: 'tools', label: Text(context.t('Tools'))),
                ButtonSegment(value: 'media', label: Text(context.t('Media'))),
                ButtonSegment(
                  value: 'inspector',
                  label: Text(context.t('Inspect')),
                ),
              ],
              showSelectedIcon: false,
              selected: {tab},
              onSelectionChanged: (values) => onTabChanged(values.first),
            ),
          ),
          Expanded(
            child: switch (tab) {
              'media' => _MediaBinPanel(
                controller: controller,
                onImport: onImport,
                panelKey: const Key('media-bin-panel'),
              ),
              'inspector' => ListView(
                key: const Key('side-panel-inspector'),
                padding: const EdgeInsets.all(TcSpacing.md),
                children: [
                  _InspectorProperties(
                    controller: controller,
                    onAction: onAction,
                  ),
                ],
              ),
              _ => ListView(
                key: const Key('side-panel-tools'),
                padding: const EdgeInsets.all(TcSpacing.md),
                children: [_ToolsList(onToolTap: onToolTap)],
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// Transition preview blend: incoming frame over the outgoing
/// stage at the xfade progress export encodes, with the shaped
/// geometry measured from FFmpeg `xfade` (slice A,
/// tongcut_motion `xfadePreviewAt`): cosine-window soft shapes
/// (circle/vert/horz/smooth/diag/radial), exact dissolve hash
/// pattern, fadeblack/white fast-out/slow-in coefficients via a
/// colour overlay, crop-to-black phases, squeeze bands (h =
/// top/bottom, measured), zoomin second-half, slide/wipe edges,
/// pixelize blocks and hblur. The alpha/overlay masks are
/// generated from the model at capped resolution and cached;
/// mean alpha diff vs FFmpeg synthetic frames is measured by
/// packages/tongcut_motion/tool/xfade_parity_check.dart.
/// Slice F: distance/slice alpha exact models, fade tables,
/// pixelize/hblur/zoomin refits. Slice H: slice sampling is
/// identity (measured), squeeze/zoomin outgoing scale and
/// fadegrays two-sided desaturation wrap the base layer,
/// pixelize downscales to the measured integer cell grid.
/// Labelled approximations: distance mid colour distance
/// assumed, pixelize cell phase, diag/radial alpha fits.
/// Device NOT RUN.
class TransitionBlendPreview extends StatefulWidget {
  const TransitionBlendPreview({
    super.key,
    required this.frame,
    required this.kind,
    required this.direction,
    required this.progress,
    this.xfadeOverride,
    this.fadeThrough = 'none',
  });

  final List<int> frame;
  final String kind;
  final String direction;
  final double progress;
  final String? xfadeOverride;
  final String fadeThrough;

  /// The xfade primitive this preview models, or null for spin
  /// (no xfade equivalent; rotate+fade approximation, labelled
  /// in the Edit sheet).
  String? get primitive => transitionPrimitiveFor(
    kind: kind,
    direction: direction,
    xfadeOverride: xfadeOverride,
    fadeThrough: fadeThrough,
  );

  @override
  State<TransitionBlendPreview> createState() => _TransitionBlendPreviewState();
}

class _TransitionBlendPreviewState extends State<TransitionBlendPreview> {
  ui.Image? _mask;
  ui.Image? _overlayMask;
  String? _maskKey;

  // Generated alpha masks, keyed by primitive|progress|size.
  // Bounded: a scrub through one transition at 1/120 progress
  // steps reuses entries; evicted images are disposed.
  static final Map<String, (ui.Image, ui.Image?)> _maskCache = {};

  void _ensureMask(String primitive, double p, double w, double h) {
    final maskW = math.min(256, math.max(16, w.round()));
    final maskH = math.max(16, (maskW * h / w).round());
    final bucket = (p * 120).round();
    final key = '$primitive|$bucket|${maskW}x$maskH';
    if (key == _maskKey) return;
    _maskKey = key;
    final cached = _maskCache[key];
    if (cached != null) {
      _mask = cached.$1;
      _overlayMask = cached.$2;
      return;
    }
    final progress = bucket / 120;
    final aspect = w / h;
    final alphaPixels = Uint8List(maskW * maskH * 4);
    final overlayPixels = Uint8List(maskW * maskH * 4);
    var overlayNeeded = false;
    var overlayRgb = 0;
    for (var y = 0; y < maskH; y++) {
      for (var x = 0; x < maskW; x++) {
        final sample = motion.xfadePreviewAt(
          primitive,
          progress,
          (x + 0.5) / maskW,
          (y + 0.5) / maskH,
          aspect: aspect,
          // Dissolve hash is in export-frame pixels; stage mask
          // pixels are the honest preview equivalent. Pixel
          // size enables xfade's pixel/size hard-edge rule.
          pixelX: x,
          pixelY: y,
          pixelWidth: maskW,
          pixelHeight: maskH,
        );
        final i = (y * maskW + x) * 4;
        alphaPixels[i] = 255;
        alphaPixels[i + 1] = 255;
        alphaPixels[i + 2] = 255;
        alphaPixels[i + 3] = (sample.incomingAlpha * 255).round();
        if (sample.overlayAlpha > 0) overlayNeeded = true;
        overlayRgb = sample.overlayRgb;
        overlayPixels[i] = (overlayRgb >> 16) & 0xFF;
        overlayPixels[i + 1] = (overlayRgb >> 8) & 0xFF;
        overlayPixels[i + 2] = overlayRgb & 0xFF;
        overlayPixels[i + 3] = (sample.overlayAlpha * 255).round();
      }
    }
    void decode(Uint8List pixels, void Function(ui.Image) done) {
      ui.decodeImageFromPixels(
        pixels,
        maskW,
        maskH,
        ui.PixelFormat.rgba8888,
        done,
      );
    }

    decode(alphaPixels, (image) {
      if (!mounted || _maskKey != key) return;
      if (!overlayNeeded) {
        _storeMask(key, image, null);
        setState(() {
          _mask = image;
          _overlayMask = null;
        });
        return;
      }
      decode(overlayPixels, (overlay) {
        if (!mounted || _maskKey != key) return;
        _storeMask(key, image, overlay);
        setState(() {
          _mask = image;
          _overlayMask = overlay;
        });
      });
    });
  }

  void _storeMask(String key, ui.Image mask, ui.Image? overlay) {
    _maskCache[key] = (mask, overlay);
    while (_maskCache.length > 24) {
      final evicted = _maskCache.remove(_maskCache.keys.first);
      if (evicted != null && evicted.$1 != _mask) {
        evicted.$1.dispose();
        evicted.$2?.dispose();
      }
    }
  }

  Shader _maskShader(ui.Image? mask, Rect rect, double fallbackAlpha) {
    if (mask == null) {
      // Mask still generating: uniform alpha at progress, never
      // the unblended incoming frame.
      return LinearGradient(
        colors: [
          Color.fromRGBO(255, 255, 255, fallbackAlpha),
          Color.fromRGBO(255, 255, 255, fallbackAlpha),
        ],
      ).createShader(rect);
    }
    return ImageShader(
      mask,
      TileMode.clamp,
      TileMode.clamp,
      Matrix4.diagonal3Values(
        rect.width / mask.width,
        rect.height / mask.height,
        1,
      ).storage,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.progress.clamp(0.0, 1.0);
    final primitive = widget.primitive;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        Widget image = Image.memory(
          Uint8List.fromList(widget.frame),
          fit: BoxFit.contain,
          gaplessPlayback: true,
        );
        if (primitive == null) {
          // Spin: no xfade equivalent (not offered for pack
          // transitions); rotate+fade approximation.
          return Transform.rotate(
            angle:
                (widget.direction == 'counterClockwise' ? -1 : 1) *
                (1 - p) *
                math.pi /
                2,
            child: Opacity(opacity: p, child: image),
          );
        }
        _ensureMask(primitive, p, w, h);
        final centre = motion.xfadePreviewAt(
          primitive,
          p,
          0.5,
          0.5,
          aspect: w / h,
        );
        if (centre.pixelizeBlock > 1.5) {
          // Slice H: FFmpeg box-averages to an integer cell
          // grid; downscale to exactly that many cells (cell
          // phase labelled in docs/PREVIEW_PARITY.md).
          image = FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: motion.pixelizeCellCount(w, p).toDouble(),
              height: motion.pixelizeCellCount(h, p).toDouble(),
              child: Image.memory(
                Uint8List.fromList(widget.frame),
                fit: BoxFit.fill,
                filterQuality: FilterQuality.none,
                gaplessPlayback: true,
              ),
            ),
          );
        }
        if (centre.desaturationFactor < 0.999) {
          // Fadegrays incoming re-saturation (slice H
          // two-sided factors; outgoing desaturation wraps
          // the base layer in _outgoingTransitionWrap).
          image = ColorFiltered(
            colorFilter: ColorFilter.matrix(
              averageDesaturationMatrix(centre.desaturationFactor),
            ),
            child: image,
          );
        }
        if (centre.blurSigmaFraction > 0) {
          image = ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: centre.blurSigmaFraction * w,
              sigmaY: 0,
            ),
            child: image,
          );
        }
        if (centre.incomingScale != 1) {
          image = Transform.scale(scale: centre.incomingScale, child: image);
        }
        if (centre.incomingOffsetX != 0 || centre.incomingOffsetY != 0) {
          image = Transform.translate(
            offset: Offset(
              centre.incomingOffsetX * w,
              centre.incomingOffsetY * h,
            ),
            child: image,
          );
        }
        final masked = ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => _maskShader(_mask, rect, p),
          child: image,
        );
        if (_overlayMask == null) return masked;
        return Stack(
          fit: StackFit.expand,
          children: [
            ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => _maskShader(_overlayMask, rect, 0),
              child: ColoredBox(color: Color(0xFF000000 | centre.overlayRgb)),
            ),
            masked,
          ],
        );
      },
    );
  }
}

/// Legacy clip-geometry transition clippers, superseded by the
/// measured alpha-mask model above (kept for existing tests;
/// squeeze side bands here are squeezev geometry, not squeezeh).
class TransitionCircleClipper extends CustomClipper<Path> {
  const TransitionCircleClipper(this.radius);
  final double radius;
  @override
  Path getClip(Size size) => Path()
    ..addOval(
      Rect.fromCircle(
        center: Offset(size.width / 2, size.height / 2),
        radius: radius,
      ),
    );
  @override
  bool shouldReclip(TransitionCircleClipper old) => old.radius != radius;
}

class TransitionDiagonalClipper extends CustomClipper<Path> {
  const TransitionDiagonalClipper(
    this.progress, {
    required this.fromBottomRight,
  });
  final double progress;
  final bool fromBottomRight;
  @override
  Path getClip(Size size) {
    // Diagonal sweep: the revealed region is where
    // (x/w + y/h) passes the sweep line (diagtl reveals from
    // bottom-right, diagtr from bottom-left; measured).
    final t = progress * 2;
    final w = size.width;
    final h = size.height;
    final points = <Offset>[];
    // Polygon of {(x,y): x/w + y/h >= 2 - t} clipped to rect,
    // mirrored for diagtr.
    Offset map(double x, double y) =>
        fromBottomRight ? Offset(x, y) : Offset(w - x, y);
    final corners = [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)];
    for (var i = 0; i < 4; i++) {
      final (x1, y1) = corners[i];
      final (x2, y2) = corners[(i + 1) % 4];
      final v1 = x1 / w + y1 / h;
      final v2 = x2 / w + y2 / h;
      if (v1 >= 2 - t) points.add(map(x1, y1));
      if ((v1 - (2 - t)) * (v2 - (2 - t)) < 0) {
        final f = ((2 - t) - v1) / (v2 - v1);
        points.add(map(x1 + (x2 - x1) * f, y1 + (y2 - y1) * f));
      }
    }
    if (points.isEmpty) return Path();
    return Path()..addPolygon(points, true);
  }

  @override
  bool shouldReclip(TransitionDiagonalClipper old) =>
      old.progress != progress || old.fromBottomRight != fromBottomRight;
}

class TransitionSideBandsClipper extends CustomClipper<Path> {
  const TransitionSideBandsClipper(this.fraction);
  final double fraction;
  @override
  Path getClip(Size size) {
    final band = size.width * fraction.clamp(0.0, 0.5);
    return Path()
      ..addRect(Rect.fromLTWH(0, 0, band, size.height))
      ..addRect(Rect.fromLTWH(size.width - band, 0, band, size.height));
  }

  @override
  bool shouldReclip(TransitionSideBandsClipper old) => old.fraction != fraction;
}

class TransitionRadialClipper extends CustomClipper<Path> {
  const TransitionRadialClipper(this.progress);
  final double progress;
  @override
  Path getClip(Size size) {
    // Angular sweep clockwise from the top (measured radial).
    final centre = Offset(size.width / 2, size.height / 2);
    final radius = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    final sweep = progress.clamp(0.0, 1.0) * math.pi * 2;
    return Path()
      ..moveTo(centre.dx, centre.dy)
      ..arcTo(
        Rect.fromCircle(center: centre, radius: radius),
        -math.pi / 2,
        sweep,
        false,
      )
      ..close();
  }

  @override
  bool shouldReclip(TransitionRadialClipper old) => old.progress != progress;
}

/// Relink/repair dialog (slice 11).
class _RelinkDialog extends StatefulWidget {
  const _RelinkDialog({required this.controller});
  final EditorController controller;

  @override
  State<_RelinkDialog> createState() => _RelinkDialogState();
}

class _RelinkDialogState extends State<_RelinkDialog> {
  final _folderController = TextEditingController();
  final Map<String, TextEditingController> _pathControllers = {};
  String? _note;

  EditorController get controller => widget.controller;

  @override
  void dispose() {
    _folderController.dispose();
    for (final c in _pathControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _relinkOne(String mediaId) async {
    final path = _pathControllers[mediaId]?.text.trim() ?? '';
    if (path.isEmpty) {
      setState(() => _note = 'Enter the replacement file path first.');
      return;
    }
    final verdict = await controller.checkRelink(mediaId, path);
    if (!mounted) return;
    if (verdict.isRefused) {
      setState(() => _note = 'Relink refused: ${verdict.summary}');
      return;
    }
    var accept = false;
    if (verdict.needsConfirmation) {
      accept =
          await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(context.t('Replacement differs')),
              content: Text(
                context.t(
                  '{0}\n\nRelink anyway? Clips keep their timing and effects.',
                  [verdict.summary],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(context.t('Cancel')),
                ),
                FilledButton(
                  key: const Key('relink-confirm-warnings'),
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(context.t('Relink anyway')),
                ),
              ],
            ),
          ) ??
          false;
      if (!accept || !mounted) return;
    }
    final ok = await controller.relinkMedia(
      mediaId,
      path,
      acceptWarnings: accept,
    );
    if (mounted) {
      setState(() => _note = controller.status);
      if (ok && controller.missingMedia.isEmpty) {
        Navigator.of(context).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final missing = controller.missingMedia;
    final changed = controller.changedMedia;
    return AlertDialog(
      title: Text(context.t('Missing media')),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (missing.isEmpty && changed.isEmpty)
                Text(context.t('All project media is present.')),
              for (final health in missing) ...[
                Text(context.tKnown(health.label), style: TcType.label),
                Text(context.tStrict(health.detail), style: TcType.caption),
                if (health.asset != null) ...[
                  TextField(
                    key: Key('relink-path-${health.mediaId}'),
                    controller: _pathControllers.putIfAbsent(
                      health.mediaId,
                      TextEditingController.new,
                    ),
                    decoration: InputDecoration(
                      labelText: context.t('Replacement file path'),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      key: Key('relink-apply-${health.mediaId}'),
                      onPressed: () => _relinkOne(health.mediaId),
                      child: Text(context.t('Relink')),
                    ),
                  ),
                ],
                const SizedBox(height: TcSpacing.sm),
              ],
              for (final health in changed) ...[
                Text(context.tKnown(health.label), style: TcType.label),
                Text(context.tStrict(health.detail), style: TcType.caption),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton(
                    key: Key('relink-accept-${health.mediaId}'),
                    onPressed: () async {
                      await controller.acceptChangedMedia(health.mediaId);
                      if (mounted) setState(() => _note = controller.status);
                    },
                    child: Text(context.t('Accept changed file')),
                  ),
                ),
                const SizedBox(height: TcSpacing.sm),
              ],
              const Divider(),
              Text(context.t('Relink all from a folder'), style: TcType.label),
              Text(
                context.t(
                  'Matches by content hash, then name+size, then unique name. Ambiguous files are never guessed.',
                ),
                style: TcType.caption,
              ),
              TextField(
                key: const Key('relink-folder-field'),
                controller: _folderController,
                decoration: InputDecoration(
                  labelText: context.t('Folder path'),
                  hintText: '/home/you/Videos',
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: const Key('relink-folder-apply'),
                  onPressed: () async {
                    await controller.relinkAllFromFolder(
                      _folderController.text,
                    );
                    if (mounted) setState(() => _note = controller.status);
                  },
                  child: Text(context.t('Relink all')),
                ),
              ),
              if (_note != null) ...[
                const SizedBox(height: TcSpacing.sm),
                Text(
                  context.tStrict(_note!),
                  key: const Key('relink-note'),
                  style: TcType.caption,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Close')),
        ),
      ],
    );
  }
}
