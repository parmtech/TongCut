import 'dart:io';
import 'dart:typed_data';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;

import '../design/tokens.dart';
import '../editor/native_media_bridge.dart';
import '../editor/svg_sticker.dart';
import '../home/draft_store.dart';
import '../home/drafts_directory.dart';
import '../home/library_packs.dart'
    show loadLibraryFilters, loadLibraryShapeStickerIds;
import '../home/template_catalog.dart';
import '../beauty/beauty_export_prerender.dart' show downscaleForDetection;
import '../beauty/beauty_preview.dart' show encodeBmp, uiImageToRgba;
import '../beauty/face_landmarker_service.dart';
import '../photo/photo_effects.dart';
import '../photo/photo_exporter.dart';
import '../l10n/app_locale.dart';

/// Photo editor entry (L2), wired to the real photo-mode model
/// ([beauty.PhotoEditSession] in tongcut_beauty).
///
/// What is real: loading an image file from a path (decoded for its
/// true pixel size), crop-aspect math ([beauty.cropForAspect] via
/// `withAspect`), quarter-turn rotation, horizontal flip, K4 own
/// filter choices + strength, beauty strengths, text overlays and
/// own SVG shape stickers (painted in preview, drawn in export),
/// multi-photo collage (real photos in [beauty.collageLayout]
/// cells, preview = export geometry), background blur (blurred
/// cover-fill behind the sharp fitted photo; classic fill blur,
/// no AI segmentation), saving /
/// reloading the session JSON via [DraftStore], and photo export
/// (M2): the session renders to a PNG file (crop/rotate/flip/filter
/// colour matrix/text overlays) in the app exports directory and,
/// on Android/iOS, publishes to the gallery/Photos. Drafts/session
/// storage on mobile is the app-support directory resolved through
/// the platform channel — no temp fallback.
///
/// Honest limits (labelled in the UI and in export warnings): the
/// filter colour matrix does not model gamma/hue (preview and
/// export share the same matrix). Beauty renders on-device via
/// MediaPipe Face Landmarker (slice 18) in preview and export;
/// no face / detector unavailable is labelled, never silent.
class PhotoScreen extends StatefulWidget {
  const PhotoScreen({
    super.key,
    this.store,
    this.storeLoader,
    this.filterLoader,
    this.nativeBridge,
    this.photoExporter = const PhotoExporter(),
  });

  /// Injectable for tests; defaults to [openDefaultDraftStore]
  /// (app-support drafts on mobile, desktop rules otherwise).
  final DraftStore? store;

  /// Injectable async store resolution for tests.
  final Future<DraftStore> Function()? storeLoader;

  /// Injectable for tests; defaults to bundled + installed filters.
  final Future<List<assets.FilterPreset>> Function()? filterLoader;

  /// Gallery/exports bridge for photo export; defaults to the
  /// platform bridge on Android/iOS, null on desktop (export then
  /// writes to `<drafts>/exports` and says so).
  final NativeMediaBridge? nativeBridge;

  /// Injectable photo renderer for tests.
  final PhotoExporter photoExporter;

  @override
  State<PhotoScreen> createState() => _PhotoScreenState();
}

class _PhotoScreenState extends State<PhotoScreen> {
  DraftStore? _storeOrNull;
  String? _storeError;
  bool _exporting = false;
  late final NativeMediaBridge? _bridge =
      widget.nativeBridge ?? defaultNativeBridge();
  final TextEditingController _pathController = TextEditingController();

  DraftStore get _store => _storeOrNull!;

  beauty.PhotoEditSession? _session;

  // Slice 18 beautified preview (downscaled copy; export renders
  // full resolution through the same application path).
  Uint8List? _beautyPreviewBytes;
  String? _beautyPreviewNote;
  int _beautyPreviewGeneration = 0;
  List<assets.FilterPreset> _filters = const [];
  List<String> _shapeStickerIds = kStarterStickerIds;
  String _status = 'Enter an image file path to start a photo edit.';
  final TextEditingController _collagePathController = TextEditingController();
  List<String> _savedSessions = const [];

  static const _beautyParams = [
    beauty.BeautyParameter.skinSmooth,
    beauty.BeautyParameter.teethWhitening,
    beauty.BeautyParameter.eyeBrightening,
    beauty.BeautyParameter.portraitLight,
  ];

  @override
  void initState() {
    super.initState();
    final injected = widget.store;
    if (injected != null) {
      _storeOrNull = injected;
      _savedSessions = injected.listPhotoSessions();
    } else {
      _resolveStore();
    }
    (widget.filterLoader ?? loadLibraryFilters)()
        .then((filters) {
          if (mounted) setState(() => _filters = filters);
        })
        .catchError((Object e) {
          if (mounted) {
            setState(() => _status = 'Starter filters failed to load: $e');
          }
        });
    loadLibraryShapeStickerIds()
        .then((ids) {
          if (mounted) setState(() => _shapeStickerIds = ids);
        })
        .catchError((Object e) {
          if (mounted) {
            setState(() => _status = 'Sticker packs failed to load: $e');
          }
        });
  }

  @override
  void dispose() {
    _pathController.dispose();
    _collagePathController.dispose();
    super.dispose();
  }

  Future<void> _resolveStore() async {
    try {
      final store = await (widget.storeLoader ?? openDefaultDraftStore)();
      if (!mounted) return;
      setState(() {
        _storeOrNull = store;
        _savedSessions = store.listPhotoSessions();
        _storeError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _storeError = '$e';
        _status = 'Drafts could not be opened. $e';
      });
    }
  }

  /// Renders the session to a PNG and, on mobile, publishes it to
  /// the gallery/Photos (M2). Warnings (beauty/stickers/gamma-hue
  /// not rendered) are shown, never silently dropped.
  Future<void> _exportPhoto() async {
    final session = _session;
    if (session == null || _exporting) return;
    if (_storeOrNull == null) {
      setState(
        () => _status =
            'Drafts directory is not ready yet; export is disabled '
            'until it resolves.',
      );
      return;
    }
    assets.FilterPreset? preset;
    final choice = session.filter;
    if (choice != null) {
      for (final f in _filters) {
        if (f.id == choice.filterId) preset = f;
      }
    }
    setState(() {
      _exporting = true;
      _status = 'Exporting photo…';
    });
    try {
      final outcome = await exportPhotoSession(
        session: session,
        store: _store,
        bridge: _bridge,
        preset: preset,
        exporter: widget.photoExporter,
      );
      if (!mounted) return;
      final result = outcome.result;
      final where = outcome.galleryId != null
          ? 'saved to gallery (${outcome.galleryId})'
          : outcome.publishError != null
          ? 'written to ${result.file.path} '
                '(gallery publish failed: ${outcome.publishError})'
          : 'written to ${result.file.path}';
      setState(() {
        _status =
            'Photo exported ${result.width}×${result.height}px — '
            '$where.'
            '${result.warnings.isEmpty ? '' : ' Not rendered: ${result.warnings.join(' ')}'}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = 'Photo export failed: $e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  beauty.PhotoEditSession _copy(
    beauty.PhotoEditSession s, {
    beauty.PhotoAspect? aspect,
    beauty.NormRect? crop,
    int? rotationQuarterTurns,
    bool? flipHorizontal,
    Object? filter = _unset,
    beauty.BeautySettings? beautySettings,
    List<beauty.PhotoTextOverlay>? texts,
    List<beauty.PhotoSticker>? stickers,
    List<String>? collageImageRefs,
    beauty.CollageStyle? collageStyle,
    double? backgroundBlurSigma,
    List<beauty.PhotoEffectChoice>? effects,
  }) {
    return beauty.PhotoEditSession(
      imageRef: s.imageRef,
      imageWidth: s.imageWidth,
      imageHeight: s.imageHeight,
      aspect: aspect ?? s.aspect,
      crop: crop ?? s.crop,
      rotationQuarterTurns: rotationQuarterTurns ?? s.rotationQuarterTurns,
      flipHorizontal: flipHorizontal ?? s.flipHorizontal,
      filter: identical(filter, _unset)
          ? s.filter
          : filter as beauty.PhotoFilterChoice?,
      beauty: beautySettings ?? s.beauty,
      texts: texts ?? s.texts,
      stickers: stickers ?? s.stickers,
      collageImageRefs: collageImageRefs ?? s.collageImageRefs,
      collageStyle: collageStyle ?? s.collageStyle,
      backgroundBlurSigma: backgroundBlurSigma ?? s.backgroundBlurSigma,
      effects: effects ?? s.effects,
    );
  }

  /// Adds one real photo to the collage (slice 7): the file must
  /// exist and decode, or nothing changes and the status says why.
  Future<void> _addCollagePhoto() async {
    final session = _session;
    if (session == null) return;
    if (session.collageCount >= 9) {
      setState(() => _status = 'Collage is full (9 photos). Remove one first.');
      return;
    }
    final path = _collagePathController.text.trim();
    if (path.isEmpty) {
      setState(() => _status = 'Enter a collage photo file path first.');
      return;
    }
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final w = frame.image.width;
      final h = frame.image.height;
      frame.image.dispose();
      codec.dispose();
      _collagePathController.clear();
      _update(
        _copy(session, collageImageRefs: [...session.collageImageRefs, path]),
        'Collage photo added (${w}x$h) — '
        '${session.collageCount + 1} photos; preview cells are '
        'exactly what photo export renders.',
      );
    } on FileSystemException catch (e) {
      setState(() => _status = 'Could not read collage photo: ${e.message}');
    } catch (e) {
      setState(() => _status = 'Could not decode collage photo: $e');
    }
  }

  void _removeCollagePhoto(int index) {
    final session = _session;
    if (session == null) return;
    final refs = [...session.collageImageRefs]..removeAt(index);
    _update(
      _copy(session, collageImageRefs: refs),
      refs.isEmpty
          ? 'Collage cleared — back to the single photo.'
          : 'Collage photo removed — ${refs.length + 1} photos left.',
    );
  }

  static const Object _unset = Object();

  Future<void> _loadImage() async {
    final path = _pathController.text.trim();
    if (path.isEmpty) {
      setState(() => _status = 'Enter an image file path first.');
      return;
    }
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      setState(() {
        _session = beauty.PhotoEditSession(
          imageRef: path,
          imageWidth: image.width,
          imageHeight: image.height,
        );
        _status =
            'Loaded ${image.width}×${image.height} — crop, filter and '
            'overlays below edit the real photo session.';
      });
      image.dispose();
    } on FileSystemException catch (e) {
      setState(() => _status = 'Could not read image: ${e.message}');
    } catch (e) {
      setState(() => _status = 'Could not decode image: $e');
    }
  }

  void _update(beauty.PhotoEditSession session, [String? status]) {
    _refreshBeautyPreview(session);
    setState(() {
      _session = session;
      if (status != null) _status = status;
    });
  }

  Future<void> _addText() async {
    final session = _session;
    if (session == null) return;
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Add text')),
        content: TextField(
          key: const Key('photo-text-field'),
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: context.t('Text')),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            key: const Key('photo-text-confirm'),
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(context.t('Add')),
          ),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    _update(
      _copy(
        session,
        texts: [
          ...session.texts,
          beauty.PhotoTextOverlay(
            id: 'text-${session.texts.length + 1}',
            text: text.trim(),
            bounds: const beauty.NormRect(0.1, 0.8, 0.8, 0.12),
          ),
        ],
      ),
      'Text overlay added (recorded in the session).',
    );
  }

  void _addSticker(String assetId) {
    final session = _session;
    if (session == null) return;
    _update(
      _copy(
        session,
        stickers: [
          ...session.stickers,
          beauty.PhotoSticker(
            id: 'sticker-${session.stickers.length + 1}',
            assetId: assetId,
            bounds: const beauty.NormRect(0.75, 0.05, 0.2, 0.2),
          ),
        ],
      ),
      'Sticker "$assetId" added (shown in preview, drawn in export).',
    );
  }

  void _saveSession() {
    final session = _session;
    if (session == null) return;
    if (_storeOrNull == null) {
      setState(
        () => _status =
            'Drafts directory is not ready yet; save is disabled '
            'until it resolves.',
      );
      return;
    }
    final base = session.imageRef.split('/').last.split('.').first;
    final name = 'photo-$base';
    try {
      final file = _store.savePhotoSession(name, session);
      setState(() {
        _savedSessions = _store.listPhotoSessions();
        _status = 'Photo session saved to ${file.path}.';
      });
    } on FileSystemException catch (e) {
      setState(() => _status = 'Save failed: ${e.message}');
    }
  }

  void _loadSaved(String name) {
    if (_storeOrNull == null) return;
    try {
      final session = _store.loadPhotoSession(name);
      _pathController.text = session.imageRef;
      _update(
        session,
        'Loaded saved photo session "$name" (${session.imageWidth}×'
        '${session.imageHeight}).',
      );
    } catch (e) {
      setState(() => _status = 'Could not load photo session: $e');
    }
  }

  /// Re-renders the beautified preview when beauty is active.
  /// Failures keep the original preview and label why.
  Future<void> _refreshBeautyPreview(beauty.PhotoEditSession session) async {
    final generation = ++_beautyPreviewGeneration;
    if (session.beauty.isIdentity) {
      if (mounted && _beautyPreviewBytes != null) {
        setState(() {
          _beautyPreviewBytes = null;
          _beautyPreviewNote = null;
        });
      }
      return;
    }
    try {
      final bytes = await File(session.imageRef).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final rgba = await uiImageToRgba(frame.image);
      frame.image.dispose();
      codec.dispose();
      if (rgba == null || !mounted || generation != _beautyPreviewGeneration) {
        return;
      }
      final small = downscaleForDetection(rgba, maxWidth: 720);
      final result = await detectAndApplyBeauty(
        small,
        session.beauty,
        detector: widget.photoExporter.beautyDetector,
      );
      if (!mounted || generation != _beautyPreviewGeneration) return;
      setState(() {
        _beautyPreviewBytes = encodeBmp(result.image);
        _beautyPreviewNote = result.notes.isEmpty
            ? 'Beauty preview: on-device face detection; export '
                  'renders the same beauty at full resolution.'
            : result.notes.join(' ');
      });
    } on Object catch (e) {
      if (!mounted || generation != _beautyPreviewGeneration) return;
      setState(() {
        _beautyPreviewBytes = null;
        _beautyPreviewNote =
            'Beauty preview unavailable ($e); export will label '
            'whether beauty applied.';
      });
    }
  }

  /// Preview colour matrix for a K4 filter preset at the chosen
  /// strength — the exact matrix photo export renders with
  /// ([photoFilterColorMatrix]), so preview = export for colour.
  /// Gamma/hue are not modelled in either.
  ColorFilter? _previewFilter(beauty.PhotoEditSession session) {
    final choice = session.filter;
    if (choice == null || choice.strength == 0) return null;
    assets.FilterPreset? preset;
    for (final f in _filters) {
      if (f.id == choice.filterId) preset = f;
    }
    if (preset == null) return null;
    return ColorFilter.matrix(
      photoFilterColorMatrix(preset, choice.normalisedStrength),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      key: const Key('photo-screen'),
      appBar: AppBar(
        title: Semantics(header: true, child: Text(context.t('Photo editor'))),
      ),
      body: ListView(
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('photo-path-field'),
                  controller: _pathController,
                  decoration: InputDecoration(
                    labelText: context.t('Image file path'),
                    hintText: '/home/you/Pictures/photo.jpg',
                  ),
                  onSubmitted: (_) => _loadImage(),
                ),
              ),
              const SizedBox(width: TcSpacing.sm),
              FilledButton(
                key: const Key('photo-load-button'),
                onPressed: _loadImage,
                child: Text(context.t('Load')),
              ),
            ],
          ),
          const SizedBox(height: TcSpacing.xs),
          Text(
            context.tStrict(_status),
            key: const Key('photo-status'),
            style: TcType.caption,
          ),
          if (_storeError != null)
            Text(
              context.t('Drafts unavailable: {0}', [_storeError]),
              key: const Key('photo-store-error'),
              style: TcType.caption,
            ),
          const SizedBox(height: TcSpacing.md),
          if (session == null)
            const _PhotoEmptyState()
          else ...[
            _preview(session),
            const SizedBox(height: TcSpacing.sm),
            Text(
              context.t('Output {0}×{1}px · aspect {2} · crop {3}%×{4}%', [
                session.outputPixelSize.width,
                session.outputPixelSize.height,
                session.aspect.name,
                (session.crop.width * 100).round(),
                (session.crop.height * 100).round(),
              ]),
              key: const Key('photo-output-size'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Crop'),
            Wrap(
              spacing: TcSpacing.sm,
              children: [
                for (final aspect in beauty.PhotoAspect.values)
                  ChoiceChip(
                    key: Key('photo-aspect-${aspect.name}'),
                    label: Text(context.tKnown(_aspectLabel(aspect))),
                    selected: session.aspect == aspect,
                    onSelected: (_) => _update(session.withAspect(aspect)),
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.sm),
            Wrap(
              spacing: TcSpacing.sm,
              children: [
                OutlinedButton.icon(
                  key: const Key('photo-rotate'),
                  onPressed: () => _update(
                    _copy(
                      session,
                      rotationQuarterTurns: session.rotationQuarterTurns + 1,
                    ),
                  ),
                  icon: const Icon(Icons.rotate_right),
                  label: Text(context.t('Rotate')),
                ),
                OutlinedButton.icon(
                  key: const Key('photo-flip'),
                  onPressed: () => _update(
                    _copy(session, flipHorizontal: !session.flipHorizontal),
                  ),
                  icon: const Icon(Icons.flip),
                  label: Text(context.t('Flip')),
                ),
              ],
            ),
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Filter (own starter pack)'),
            Wrap(
              spacing: TcSpacing.sm,
              runSpacing: TcSpacing.sm,
              children: [
                ChoiceChip(
                  key: const Key('photo-filter-none'),
                  label: Text(context.t('None')),
                  selected: session.filter == null,
                  onSelected: (_) => _update(_copy(session, filter: null)),
                ),
                for (final preset in _filters)
                  ChoiceChip(
                    key: Key('photo-filter-${preset.id}'),
                    label: Text(context.tKnown(preset.name)),
                    selected: session.filter?.filterId == preset.id,
                    onSelected: (_) => _update(
                      _copy(
                        session,
                        filter: beauty.PhotoFilterChoice(
                          filterId: preset.id,
                          strength: session.filter?.strength ?? 100,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (session.filter != null) ...[
              Row(
                children: [
                  Text(context.t('Strength'), style: TcType.caption),
                  Expanded(
                    child: Slider(
                      key: const Key('photo-filter-strength'),
                      value: session.filter!.strength.toDouble(),
                      min: 0,
                      max: 100,
                      divisions: 100,
                      label: '${session.filter!.strength}',
                      onChanged: (v) => _update(
                        _copy(
                          session,
                          filter: beauty.PhotoFilterChoice(
                            filterId: session.filter!.filterId,
                            strength: v.round(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Text('${session.filter!.strength}', style: TcType.caption),
                ],
              ),
              Text(
                context.t(
                  'Preview and photo export use the same colour matrix; filter gamma/hue are not modelled yet.',
                ),
                style: TcType.caption,
              ),
            ],
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Photo effects (own library)'),
            Wrap(
              spacing: TcSpacing.sm,
              runSpacing: TcSpacing.sm,
              children: [
                for (final preset in photoModeEffects)
                  FilterChip(
                    key: Key('photo-effect-${preset.id}'),
                    label: Text(context.tKnown(preset.label)),
                    selected: session.effects.any(
                      (e) => e.effectId == preset.id,
                    ),
                    onSelected: (selected) {
                      final next = [
                        for (final e in session.effects)
                          if (e.effectId != preset.id) e,
                        if (selected)
                          beauty.PhotoEffectChoice(
                            effectId: preset.id,
                            strength: 70,
                          ),
                      ];
                      _update(_copy(session, effects: next));
                    },
                  ),
              ],
            ),
            for (final effect in session.effects)
              Row(
                children: [
                  SizedBox(
                    width: 130,
                    child: Text(
                      context.tKnown(
                        photoModeEffects
                            .firstWhere(
                              (preset) => preset.id == effect.effectId,
                              orElse: () => photoModeEffects.first,
                            )
                            .label,
                      ),
                      style: TcType.caption,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      key: Key('photo-effect-strength-${effect.effectId}'),
                      value: effect.strength.toDouble(),
                      min: 0,
                      max: 100,
                      divisions: 100,
                      label: '${effect.strength}',
                      onChanged: (v) => _update(
                        _copy(
                          session,
                          effects: [
                            for (final e in session.effects)
                              e.effectId == effect.effectId
                                  ? beauty.PhotoEffectChoice(
                                      effectId: e.effectId,
                                      strength: v.round(),
                                    )
                                  : e,
                          ],
                        ),
                      ),
                    ),
                  ),
                  Text('${effect.strength}', style: TcType.caption),
                ],
              ),
            if (session.effects.isNotEmpty)
              Text(
                context.t(
                  'Effects render the same in preview and photo export. Faded film, halftone and cross process are labelled approximations of the timeline effects.',
                ),
                style: TcType.caption,
              ),
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Beauty (on-device face detection)'),
            for (final param in _beautyParams)
              Row(
                children: [
                  SizedBox(
                    width: 130,
                    child: Text(
                      context.tKnown(param.label),
                      style: TcType.caption,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      key: Key('photo-beauty-${param.name}'),
                      value: session.beauty.strengthOf(param).toDouble(),
                      min: 0,
                      max: 100,
                      divisions: 100,
                      onChanged: (v) => _update(
                        _copy(
                          session,
                          beautySettings: session.beauty.withStrength(
                            param,
                            v.round(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Text(
                    '${session.beauty.strengthOf(param)}',
                    style: TcType.caption,
                  ),
                ],
              ),
            if (_beautyPreviewNote != null)
              Text(
                context.tStrict(_beautyPreviewNote!),
                key: const Key('photo-beauty-note'),
                style: TcType.caption,
              ),
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Text & stickers'),
            Wrap(
              spacing: TcSpacing.sm,
              runSpacing: TcSpacing.sm,
              children: [
                OutlinedButton.icon(
                  key: const Key('photo-add-text'),
                  onPressed: _addText,
                  icon: const Icon(Icons.text_fields),
                  label: Text(
                    context.t('Add text ({0})', [session.texts.length]),
                  ),
                ),
                for (final id in _shapeStickerIds)
                  ActionChip(
                    key: Key('photo-sticker-$id'),
                    avatar: SizedBox(
                      width: 24,
                      height: 24,
                      child: SvgStickerWidget(stickerId: id),
                    ),
                    label: Text(id),
                    onPressed: () => _addSticker(id),
                  ),
              ],
            ),
            if (session.texts.isNotEmpty || session.stickers.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: TcSpacing.sm),
                child: Text(
                  [
                    for (final t in session.texts) 'Text: "${t.text}"',
                    for (final s in session.stickers) 'Sticker: ${s.assetId}',
                  ].join(' · '),
                  style: TcType.caption,
                ),
              ),
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Collage (real photos, preview = export)'),
            Text(
              session.isCollage
                  ? '${session.collageCount} photos in a '
                        '${session.collageStyle.name} collage. Each '
                        'cell is cover-cropped from its photo; '
                        'export renders the same cells.'
                  : 'Add photos to build a collage (up to 9). The '
                        'main photo is the first cell.',
              key: const Key('photo-collage-summary'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('photo-collage-path-field'),
                    controller: _collagePathController,
                    decoration: InputDecoration(
                      labelText: context.t('Collage photo file path'),
                    ),
                    onSubmitted: (_) => _addCollagePhoto(),
                  ),
                ),
                const SizedBox(width: TcSpacing.sm),
                FilledButton(
                  key: const Key('photo-collage-add'),
                  onPressed: session.collageCount >= 9
                      ? null
                      : _addCollagePhoto,
                  child: Text(context.t('Add photo')),
                ),
              ],
            ),
            if (session.collageImageRefs.isNotEmpty) ...[
              const SizedBox(height: TcSpacing.sm),
              Wrap(
                spacing: TcSpacing.sm,
                runSpacing: TcSpacing.sm,
                children: [
                  for (var i = 0; i < session.collageImageRefs.length; i++)
                    InputChip(
                      key: Key('photo-collage-remove-$i'),
                      label: Text(
                        '${i + 2}. ${session.collageImageRefs[i].split('/').last}',
                      ),
                      onDeleted: () => _removeCollagePhoto(i),
                    ),
                ],
              ),
              const SizedBox(height: TcSpacing.sm),
              Wrap(
                spacing: TcSpacing.sm,
                children: [
                  for (final style in beauty.CollageStyle.values)
                    ChoiceChip(
                      key: Key('photo-collage-style-${style.name}'),
                      label: Text(context.tKnown(style.name)),
                      selected: session.collageStyle == style,
                      onSelected: (_) =>
                          _update(_copy(session, collageStyle: style)),
                    ),
                ],
              ),
            ],
            const SizedBox(height: TcSpacing.md),
            _sectionTitle('Background blur'),
            Row(
              children: [
                SizedBox(
                  width: 110,
                  child: Text(
                    context.t('Blur strength'),
                    style: TcType.caption,
                  ),
                ),
                Expanded(
                  child: Slider(
                    key: const Key('photo-background-blur'),
                    value: session.backgroundBlurSigma,
                    min: 0,
                    max: 50,
                    divisions: 50,
                    label: session.backgroundBlurSigma.round().toString(),
                    onChanged: (v) => _update(
                      _copy(
                        session,
                        backgroundBlurSigma: v,
                        // Turning blur on uncrops the photo: the
                        // chosen aspect becomes the canvas and the
                        // sharp photo fits inside blurred margins.
                        crop: v > 0 && session.backgroundBlurSigma == 0
                            ? beauty.NormRect.full
                            : session.crop,
                      ),
                    ),
                  ),
                ),
                Text(
                  session.backgroundBlurSigma.round().toString(),
                  style: TcType.caption,
                ),
              ],
            ),
            Text(
              session.backgroundBlurSigma == 0
                  ? 'Off. Turn it on, then pick a crop aspect: the '
                        'photo fits sharp inside that canvas with a '
                        'blurred fill behind it (classic fill blur, '
                        'no AI background removal).'
                  : session.aspect == beauty.PhotoAspect.original
                  ? 'Pick a crop aspect above (e.g. 9:16) so blurred '
                        'margins show around the sharp fitted photo.'
                  : 'Sharp photo fitted in the '
                        '${_aspectLabel(session.aspect)} canvas, '
                        'blurred fill behind it — preview and export '
                        'render the same composition.',
              key: const Key('photo-background-blur-note'),
              style: TcType.caption,
            ),
            const SizedBox(height: TcSpacing.lg),
            FilledButton.icon(
              key: const Key('photo-export'),
              onPressed: _exporting ? null : _exportPhoto,
              icon: const Icon(Icons.ios_share_outlined),
              label: Text(
                _exporting
                    ? 'Exporting photo…'
                    : _bridge != null
                    ? 'Export photo to gallery'
                    : 'Export photo (PNG file)',
              ),
            ),
            const SizedBox(height: TcSpacing.sm),
            OutlinedButton.icon(
              key: const Key('photo-save-session'),
              onPressed: _saveSession,
              icon: const Icon(Icons.save_outlined),
              label: Text(context.t('Save photo session')),
            ),
          ],
          if (_savedSessions.isNotEmpty) ...[
            const SizedBox(height: TcSpacing.lg),
            _sectionTitle('Saved photo sessions'),
            for (final name in _savedSessions)
              ListTile(
                key: Key('photo-saved-$name'),
                leading: const Icon(Icons.photo_outlined),
                title: Text(name),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => _loadSaved(name),
              ),
          ],
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: TcSpacing.sm),
    child: Semantics(
      header: true,
      child: Text(context.tStrict(text), style: TcType.title),
    ),
  );

  String _aspectLabel(beauty.PhotoAspect aspect) => switch (aspect) {
    beauty.PhotoAspect.original => 'Original',
    beauty.PhotoAspect.square => '1:1',
    beauty.PhotoAspect.portrait45 => '4:5',
    beauty.PhotoAspect.portrait34 => '3:4',
    beauty.PhotoAspect.story916 => '9:16',
    beauty.PhotoAspect.landscape169 => '16:9',
    beauty.PhotoAspect.landscape43 => '4:3',
  };

  Widget _preview(beauty.PhotoEditSession session) {
    final output = session.outputPixelSize;
    final ratio = output.width / math.max(1, output.height);
    Widget image = _beautyPreviewBytes != null && !session.beauty.isIdentity
        ? Image.memory(
            _beautyPreviewBytes!,
            key: const Key('photo-beauty-preview'),
            fit: BoxFit.cover,
            gaplessPlayback: true,
          )
        : Image.file(
            File(session.imageRef),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stack) => Center(
              child: Text(
                context.t('Image file no longer readable at its saved path.'),
                style: TcType.caption,
              ),
            ),
          );
    final filter = _previewFilter(session);
    if (filter != null) {
      image = ColorFiltered(colorFilter: filter, child: image);
    }
    // Photo-effect matrices stacked in session order — the
    // same matrices photo export composes (photo_effects.dart).
    for (final effect in session.effects) {
      final matrix = photoEffectColorMatrix(
        effect.effectId,
        effect.normalisedStrength,
      );
      if (matrix != null) {
        image = ColorFiltered(
          key: Key('photo-effect-preview-${effect.effectId}'),
          colorFilter: ColorFilter.matrix(matrix),
          child: image,
        );
      }
    }
    if (session.flipHorizontal) {
      image = Transform.flip(flipX: true, child: image);
    }
    if (session.normalisedQuarterTurns != 0) {
      image = RotatedBox(
        quarterTurns: session.normalisedQuarterTurns,
        child: image,
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420, maxWidth: 640),
        child: AspectRatio(
          key: const Key('photo-preview'),
          aspectRatio: ratio.clamp(0.2, 5),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(TcRadius.md),
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                fit: StackFit.expand,
                children: [
                  Container(color: TcColors.carbon900),
                  if (session.isCollage)
                    // Slice 7 collage preview: the same
                    // collageLayout cells (gap/padding 0.02) photo
                    // export renders, each cover-cropped.
                    for (var i = 0; i < session.collageCount; i++)
                      Positioned(
                        left:
                            beauty
                                .collageLayout(
                                  count: session.collageCount,
                                  style: session.collageStyle,
                                  gap: 0.02,
                                  padding: 0.02,
                                )[i]
                                .left *
                            constraints.maxWidth,
                        top:
                            beauty
                                .collageLayout(
                                  count: session.collageCount,
                                  style: session.collageStyle,
                                  gap: 0.02,
                                  padding: 0.02,
                                )[i]
                                .top *
                            constraints.maxHeight,
                        width:
                            beauty
                                .collageLayout(
                                  count: session.collageCount,
                                  style: session.collageStyle,
                                  gap: 0.02,
                                  padding: 0.02,
                                )[i]
                                .width *
                            constraints.maxWidth,
                        height:
                            beauty
                                .collageLayout(
                                  count: session.collageCount,
                                  style: session.collageStyle,
                                  gap: 0.02,
                                  padding: 0.02,
                                )[i]
                                .height *
                            constraints.maxHeight,
                        child: Image.file(
                          File(session.collageRefs[i]),
                          key: Key('photo-collage-cell-$i'),
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stack) => Container(
                            color: TcColors.carbon600,
                            alignment: Alignment.center,
                            child: Text(
                              context.t('Photo {0} unreadable', [i + 1]),
                              style: TcType.caption,
                            ),
                          ),
                        ),
                      )
                  else if (session.backgroundBlurSigma > 0) ...[
                    // Slice 7 background blur preview: blurred
                    // cover-fill behind the sharp fitted photo,
                    // sigma scaled to preview pixels — the same
                    // composition photo export renders.
                    Positioned.fill(
                      child: ImageFiltered(
                        key: const Key('photo-background-blur-preview'),
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX:
                              session.backgroundBlurSigma *
                              constraints.maxWidth /
                              math.max(1, output.width),
                          sigmaY:
                              session.backgroundBlurSigma *
                              constraints.maxWidth /
                              math.max(1, output.width),
                        ),
                        child: Image.file(
                          File(session.imageRef),
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    Center(
                      child: AspectRatio(
                        aspectRatio:
                            (session.normalisedQuarterTurns.isOdd
                                    ? session.croppedPixelSize.height /
                                          math.max(
                                            1,
                                            session.croppedPixelSize.width,
                                          )
                                    : session.croppedPixelSize.width /
                                          math.max(
                                            1,
                                            session.croppedPixelSize.height,
                                          ))
                                .clamp(0.05, 20),
                        child: image,
                      ),
                    ),
                  ] else
                    image,
                  // Photo-effect overlays (instant border /
                  // halftone dots), same geometry as export.
                  for (final effect in session.effects)
                    if (photoEffectRenderKind(effect.effectId) ==
                        PhotoEffectRender.instantBorder)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const Key('photo-instant-preview'),
                            painter: _InstantBorderPainter(
                              photoInstantBorder(effect.normalisedStrength),
                            ),
                          ),
                        ),
                      )
                    else if (photoEffectRenderKind(effect.effectId) ==
                        PhotoEffectRender.halftoneDots)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const Key('photo-halftone-preview'),
                            painter: _HalftonePainter(
                              effect.normalisedStrength,
                            ),
                          ),
                        ),
                      ),
                  // Own SVG shape stickers at their recorded
                  // bounds — the same artwork/geometry photo
                  // export draws.
                  for (final s in session.stickers)
                    Positioned(
                      left: s.bounds.left * constraints.maxWidth,
                      top: s.bounds.top * constraints.maxHeight,
                      width: s.bounds.width * constraints.maxWidth,
                      height: s.bounds.height * constraints.maxHeight,
                      child: IgnorePointer(
                        child: SvgStickerWidget(
                          key: Key('photo-preview-sticker-${s.id}'),
                          stickerId: s.assetId,
                        ),
                      ),
                    ),
                  // Text at its recorded bounds — the same geometry
                  // photo export renders.
                  for (final t in session.texts)
                    Positioned(
                      left: t.bounds.left * constraints.maxWidth,
                      top: t.bounds.top * constraints.maxHeight,
                      width: t.bounds.width * constraints.maxWidth,
                      child: Text(
                        t.text,
                        style: TextStyle(
                          color: Color.fromARGB(
                            t.colour.a,
                            t.colour.r,
                            t.colour.g,
                            t.colour.b,
                          ),
                          fontWeight: FontWeight.w700,
                          fontSize: t.fontSizeFraction * constraints.maxHeight,
                          shadows: const [Shadow(blurRadius: 4)],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InstantBorderPainter extends CustomPainter {
  const _InstantBorderPainter(this.border);
  final ({double side, double top, double bottom}) border;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFFFFFFFF);
    final side = border.side * size.width;
    canvas.drawRect(Rect.fromLTWH(0, 0, side, size.height), paint);
    canvas.drawRect(
      Rect.fromLTWH(size.width - side, 0, side, size.height),
      paint,
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, border.top * size.height),
      paint,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        0,
        size.height - border.bottom * size.height,
        size.width,
        border.bottom * size.height,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(_InstantBorderPainter old) => old.border != border;
}

class _HalftonePainter extends CustomPainter {
  const _HalftonePainter(this.strength);
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    final spacing = photoHalftoneSpacing(strength, size.width);
    final paint = Paint()
      ..color = Color.fromARGB((90 * strength).round(), 0, 0, 0);
    for (var y = spacing / 2; y < size.height; y += spacing) {
      for (var x = spacing / 2; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), spacing * 0.22, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_HalftonePainter old) => old.strength != strength;
}

class _PhotoEmptyState extends StatelessWidget {
  const _PhotoEmptyState();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: EdgeInsets.all(TcSpacing.lg),
        child: Column(
          children: [
            Icon(Icons.photo_outlined, size: 40, color: TcColors.textMuted),
            SizedBox(height: TcSpacing.sm),
            Text(
              context.t(
                'No photo loaded yet. Load an image to edit crop, filters, beauty strengths, text, stickers and collage layout — all recorded in a saveable photo session.',
              ),
              style: TcType.bodySecondary,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
