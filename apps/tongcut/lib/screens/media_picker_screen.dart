import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../design/tokens.dart';

import 'package:tongcut_core/tongcut_core.dart' as core;

import '../editor/editor_controller.dart';
import '../editor/native_media_bridge.dart';
import '../l10n/app_locale.dart';

/// One staged item in the picker grid: a freshly picked file
/// (app-private copy, not imported yet) or an already-imported
/// media-bin asset being added again.
class _PickItem {
  _PickItem.path(String path)
    : path = path,
      picked = null,
      binId = null,
      label = path.split('/').last;
  _PickItem.picked(PickedMedia item)
    : path = item.path,
      picked = item,
      binId = null,
      label = item.displayName ?? item.path.split('/').last;
  _PickItem.bin(this.binId, this.label) : path = null, picked = null;

  final String? path;
  final PickedMedia? picked;
  final String? binId;
  final String label;

  String get id => binId ?? path!;
  bool get isImage {
    final lower = label.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.gif');
  }

  bool get isAudio {
    final lower = label.toLowerCase();
    return lower.endsWith('.mp3') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.flac');
  }
}

/// Media picker first (slice 19, CapCut-style flow, own UI):
/// New project and the timeline "+" land here before the editor.
/// The system gallery/file picker (existing native bridge — Android
/// photo picker / document picker, iOS Photos/Files) returns
/// app-private copies; they are staged in this grid, tap to select
/// with order badges (tap again to remove, order renumbers), then
/// one big Add button imports them to the timeline in badge order
/// through the same probe/validate path as every other import.
/// Already-imported bin media is in the same grid for re-adding.
/// TongCut deliberately never enumerates the device gallery itself
/// (no broad storage permission), so the system picker is the
/// gallery surface and this grid is the staging/selection surface.
///
/// Pops `true` when at least one clip was added, `false`/null when
/// the user backed out with nothing added.
class MediaPickerScreen extends StatefulWidget {
  const MediaPickerScreen({super.key, required this.controller});

  final EditorController controller;

  @override
  State<MediaPickerScreen> createState() => _MediaPickerScreenState();
}

class _MediaPickerScreenState extends State<MediaPickerScreen> {
  final List<_PickItem> _items = [];
  final List<String> _order = []; // item ids in badge order
  final Map<String, Future<Uint8List?>> _thumbs = {};
  final _pathController = TextEditingController();
  bool _busy = false;

  /// Link/copy choice for the next pick (slice B), starting
  /// from the remembered Settings default.
  late core.MediaReferenceMode _mode = _controller.importModeDefault;

  EditorController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    for (final asset in _controller.mediaBin) {
      _items.add(_PickItem.bin(asset.id, asset.displayName));
    }
  }

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool gallery}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final picked = await _controller.pickMediaDetailed(
      gallery: gallery,
      mode: _mode,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      for (final media in picked) {
        if (_items.any((i) => i.path == media.path)) continue;
        final item = _PickItem.picked(media);
        _items.add(item);
        // Fresh picks start selected, in pick order — the common
        // case is "add everything I just chose".
        _order.add(item.id);
      }
      if (picked.isNotEmpty &&
          _mode == core.MediaReferenceMode.linked &&
          picked.every((m) => !m.isLinked)) {
        _notice =
            'This picker could not link the original, so the '
            'media was copied into TongCut instead.';
      }
    });
  }

  void _toggle(_PickItem item) {
    setState(() {
      if (_order.contains(item.id)) {
        _order.remove(item.id);
      } else {
        _order.add(item.id);
      }
    });
  }

  void _addPath() {
    final path = _pathController.text.trim();
    if (path.isEmpty) return;
    setState(() {
      if (!_items.any((i) => i.path == path)) {
        final item = _PickItem.path(path);
        _items.add(item);
        _order.add(item.id);
      }
      _pathController.clear();
    });
  }

  String? _notice;

  Future<void> _addSelected() async {
    if (_busy || _order.isEmpty) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    var added = 0;
    final total = _order.length;
    try {
      for (final id in List.of(_order)) {
        final item = _items.firstWhere((i) => i.id == id);
        if (item.binId != null) {
          _controller.addBinAssetToTimeline(item.binId!);
          added++;
        } else if (item.picked != null
            ? await _controller.importPickedMedia(item.picked!)
            : await _controller.importFile(item.path!, mode: _mode)) {
          added++;
        }
      }
    } catch (e) {
      _notice = 'Import failed: $e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (added == 0) {
      // Failure is not cancel: stay open and show the real reason
      // instead of landing the user in an empty draft silently.
      setState(() => _notice ??= _controller.status);
      return;
    }
    if (added < total) {
      setState(
        () => _notice = 'Imported $added of $total. ${_controller.status}',
      );
      return;
    }
    Navigator.of(context).pop(true);
  }

  Future<Uint8List?> _thumb(_PickItem item) {
    final path = item.path;
    if (path == null || item.isAudio) return Future.value(null);
    return _thumbs.putIfAbsent(path, () => _controller.extractThumbnail(path));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('media-picker'),
      appBar: AppBar(
        leading: IconButton(
          key: const Key('picker-back'),
          icon: const Icon(Icons.arrow_back),
          tooltip: context.t('Back'),
          onPressed: () => Navigator.of(context).pop(false),
        ),
        title: Text(context.t('Add media'), style: TcType.title),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TcSpacing.md,
              TcSpacing.sm,
              TcSpacing.md,
              TcSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: _SourceTile(
                    tileKey: const Key('picker-gallery'),
                    icon: Icons.photo_library_outlined,
                    label: context.t('Videos & photos'),
                    enabled: _controller.canPickMedia && !_busy,
                    onTap: () => _pick(gallery: true),
                  ),
                ),
                const SizedBox(width: TcSpacing.sm),
                Expanded(
                  child: _SourceTile(
                    tileKey: const Key('picker-files'),
                    icon: Icons.folder_open_outlined,
                    label: context.t('Files'),
                    enabled: _controller.canPickMedia && !_busy,
                    onTap: () => _pick(gallery: false),
                  ),
                ),
                const SizedBox(width: TcSpacing.sm),
                Expanded(
                  child: _SourceTile(
                    tileKey: const Key('picker-sample'),
                    icon: Icons.science_outlined,
                    label: context.t('Sample'),
                    enabled: !_busy,
                    onTap: () async {
                      final navigator = Navigator.of(context);
                      setState(() => _busy = true);
                      final ok = await _controller.addSampleClip();
                      if (mounted) navigator.pop(ok);
                    },
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TcSpacing.md,
              0,
              TcSpacing.md,
              TcSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: TcSpacing.xs,
                  children: [
                    ChoiceChip(
                      key: const Key('picker-mode-linked'),
                      label: Text(context.t('Link original')),
                      selected: _mode == core.MediaReferenceMode.linked,
                      onSelected: _busy
                          ? null
                          : (_) => setState(
                              () => _mode = core.MediaReferenceMode.linked,
                            ),
                    ),
                    ChoiceChip(
                      key: const Key('picker-mode-copied'),
                      label: Text(context.t('Copy into project')),
                      selected: _mode == core.MediaReferenceMode.copied,
                      onSelected: _busy
                          ? null
                          : (_) => setState(
                              () => _mode = core.MediaReferenceMode.copied,
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: TcSpacing.xs),
                Text(
                  _mode == core.MediaReferenceMode.linked
                      ? 'The project references the original file; '
                            'moving or deleting it will need a relink. '
                            'On iPhone/iPad, linking uses the Files '
                            'picker (Photos cannot link).'
                      : 'Media is copied into TongCut project '
                            'storage; moving the original will not '
                            'break the project.',
                  key: const Key('picker-mode-note'),
                  style: TcType.caption,
                ),
              ],
            ),
          ),
          if (!_controller.canPickMedia)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: TcSpacing.md),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('picker-path-field'),
                      controller: _pathController,
                      decoration: InputDecoration(
                        labelText: context.t('Media file path'),
                        hintText: '/home/you/Videos/clip.mp4',
                      ),
                      onSubmitted: (_) => _addPath(),
                    ),
                  ),
                  const SizedBox(width: TcSpacing.sm),
                  IconButton.filled(
                    key: const Key('picker-path-add'),
                    icon: const Icon(Icons.add),
                    tooltip: context.t('Add'),
                    onPressed: _addPath,
                  ),
                ],
              ),
            ),
          if (_notice != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                TcSpacing.md,
                0,
                TcSpacing.md,
                TcSpacing.sm,
              ),
              child: Text(
                _notice!,
                key: const Key('picker-notice'),
                style: TcType.bodySecondary,
              ),
            ),
          Expanded(
            child: _items.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.video_library_outlined,
                          size: 56,
                          color: TcColors.textMuted,
                        ),
                        const SizedBox(height: TcSpacing.md),
                        Text(
                          context.t('Tap Videos & photos to choose media'),
                          key: const Key('picker-empty'),
                          style: TcType.bodySecondary,
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  )
                : GridView.builder(
                    key: const Key('picker-grid'),
                    padding: const EdgeInsets.all(TcSpacing.md),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: TcSpacing.sm,
                          crossAxisSpacing: TcSpacing.sm,
                          childAspectRatio: 0.8,
                        ),
                    itemCount: _items.length,
                    itemBuilder: (context, i) => _gridTile(_items[i]),
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                TcSpacing.md,
                TcSpacing.sm,
                TcSpacing.md,
                TcSpacing.md,
              ),
              child: FilledButton(
                key: const Key('picker-add'),
                onPressed: _order.isEmpty || _busy ? null : _addSelected,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                  textStyle: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Text(
                  _order.isEmpty
                      ? context.t('Add')
                      : context.t('Add ({0})', [_order.length]),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gridTile(_PickItem item) {
    final badge = _order.indexOf(item.id);
    final selected = badge >= 0;
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: InkWell(
        key: Key('picker-item-${item.id}'),
        borderRadius: BorderRadius.circular(TcRadius.md),
        onTap: () => _toggle(item),
        child: Container(
          decoration: BoxDecoration(
            color: TcColors.carbon600,
            borderRadius: BorderRadius.circular(TcRadius.md),
            border: Border.all(
              color: selected ? TcColors.matteLemon : TcColors.carbon500,
              width: selected ? 2.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (item.isImage && item.path != null)
                Image.file(
                  File(item.path!),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => _kindIcon(item),
                )
              else
                FutureBuilder<Uint8List?>(
                  future: _thumb(item),
                  builder: (context, snap) {
                    final bytes = snap.data;
                    if (bytes == null) return _kindIcon(item);
                    return Image.memory(bytes, fit: BoxFit.cover);
                  },
                ),
              if (item.binId != null)
                const Positioned(
                  left: 6,
                  top: 6,
                  child: Icon(
                    Icons.inventory_2_outlined,
                    size: 16,
                    color: TcColors.textSecondary,
                  ),
                ),
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  key: Key('picker-badge-${item.id}'),
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? TcColors.matteLemon
                        : TcColors.carbon900.withValues(alpha: 0.7),
                    border: Border.all(
                      color: selected
                          ? TcColors.matteLemon
                          : TcColors.textSecondary,
                    ),
                  ),
                  child: Text(
                    selected ? '${badge + 1}' : '',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: TcColors.onMatteLemon,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: TcColors.carbon900.withValues(alpha: 0.75),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TcType.caption.copyWith(color: TcColors.textPrimary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kindIcon(_PickItem item) => Center(
    child: Icon(
      item.isAudio
          ? Icons.audiotrack_outlined
          : item.isImage
          ? Icons.image_outlined
          : Icons.movie_outlined,
      size: 36,
      color: TcColors.textMuted,
    ),
  );
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.tileKey,
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final Key tileKey;
  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: tileKey,
      borderRadius: BorderRadius.circular(TcRadius.md),
      onTap: enabled ? onTap : null,
      child: Container(
        height: 72,
        decoration: BoxDecoration(
          color: TcColors.carbon600,
          borderRadius: BorderRadius.circular(TcRadius.md),
          border: Border.all(color: TcColors.carbon500),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 28,
              color: enabled ? TcColors.matteLemon : TcColors.textMuted,
            ),
            const SizedBox(height: TcSpacing.xs),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TcType.label,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
