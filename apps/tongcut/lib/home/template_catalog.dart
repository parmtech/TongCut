import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;

/// TongCut own asset pack (K4 starter + expansions to pack 1.5.0,
/// slice D library depth 2), bundled.
///
/// The canonical pack lives at repo-root `assets/starter/`
/// (generated in-house, licence manifest there). The app bundles
/// byte-identical copies of the template/filter/transition/
/// text-style/sticker JSON+SVG, the music-loop WAVs and the manifest under
/// `apps/tongcut/assets/starter/` so they ship inside the app;
/// `test/asset_pack_test.dart` asserts the copies match the
/// canonical pack byte for byte and that every manifest asset is
/// accounted for, so the two cannot drift silently. Parsing/
/// validation is the pack model ([assets.TemplateDef] /
/// [assets.FilterPreset] / [assets.TransitionPreset] /
/// [assets.WordSticker] / [assets.TextStylePreset]) — no
/// re-definition. Music loops are bundled for the Audio-sheet
/// browser (lib/editor/music_library.dart); LUT copies are
/// drift-checked separately.
/// Template ids in display order (wedding/Punjabi/business/reel first).
const List<String> kStarterTemplateIds = [
  'punjabi-wedding-reel-9x16',
  'anand-karaj-16x9',
  'haldi-mehndi-9x16',
  'sangeet-night-9x16',
  'punjabi-birthday-9x16',
  'bhangra-reel-9x16',
  'punjabi-vlog-16x9',
  'business-promo-9x16',
  'shop-offer-1x1',
  'restaurant-reel-9x16',
  'property-tour-16x9',
  'fitness-reel-9x16',
  'reel-quick-9x16',
  'story-day-9x16',
  'before-after-9x16',
  'vlog-wide-16x9',
  'travel-montage-16x9',
  'product-square-1x1',
  'portrait-4x5',
  'mono-memory-4x5',
  'album-promo-1x1',
  'beach-day-9x16',
  'birthday-world-9x16',
  'cafe-menu-1x1',
  'city-walk-16x9',
  'family-album-4x5',
  'fashion-lookbook-9x16',
  'garden-day-4x5',
  'lesson-intro-16x9',
  'live-set-9x16',
  'match-highlights-16x9',
  'nature-walk-16x9',
  'new-year-9x16',
  'portrait-story-4x5',
  'recipe-steps-9x16',
  'study-notes-9x16',
  'tech-review-16x9',
  'training-reel-9x16',
  'travel-diary-9x16',
  'unboxing-9x16',
];

/// Filter preset ids in display order.
const List<String> kStarterFilterIds = [
  'punjabi-wedding-glow',
  'haldi-yellow',
  'mehndi-green',
  'sangeet-pop',
  'bridal-soft',
  'punjabi-festive',
  'business-clean',
  'shop-bright',
  'food-warm',
  'property-bright',
  'fitness-punch',
  'night-reel',
  'matte-lemon',
  'clean-day',
  'warm-evening',
  'cool-morning',
  'mono-ink',
  'faded-film',
  'vivid-pop',
  'soft-pastel',
  'deep-night',
  'golden-hour',
  'fresh-green',
  'rose-glow',
  'alpine-clear',
  'archive-sepia',
  'autumn-ember',
  'bakery-soft',
  'cafe-cream',
  'city-dawn',
  'city-neon',
  'classroom-clean',
  'desert-sand',
  'festival-bright',
  'forest-deep',
  'garden-party',
  'golden-portrait',
  'meadow-light',
  'mono-contrast',
  'mono-soft',
  'ocean-breeze',
  'retro-print',
  'silver-portrait',
  'spice-market',
  'stadium-night',
  'stage-spotlight',
  'studio-portrait',
  'track-daylight',
];

/// Transition preset ids in display order.
const List<String> kStarterTransitionIds = [
  'fade-soft',
  'dissolve-slow',
  'dip-black',
  'dip-white',
  'blur-dissolve',
  'wipe-left',
  'wipe-right',
  'wipe-up',
  'wipe-down',
  'diag-sweep',
  'diag-sweep-tr',
  'slide-up',
  'slide-down',
  'slide-left',
  'slide-right',
  'smooth-left',
  'smooth-right',
  'circle-open',
  'circle-close',
  'circle-crop',
  'squeeze-wide',
  'zoom-in',
  'pixel-pop',
  'radial-spin',
  'diag-sweep-bl',
  'diag-sweep-br',
  'distance-zoom',
  'fade-grays',
  'horz-close',
  'horz-open',
  'rect-crop',
  'slice-down',
  'slice-left',
  'slice-right',
  'slice-up',
  'smooth-down',
  'smooth-up',
  'squeeze-tall',
  'vert-close',
  'vert-open',
];

/// Own geometric sticker shape ids (`assets/starter/stickers/*.svg`).
/// The artwork is rendered by the editor preview + Stickers sheet,
/// composited into video export as an in-app rasterised PNG
/// overlay, and drawn in the photo preview + PNG export (see
/// lib/editor/svg_sticker.dart). Word stickers below are likewise
/// rendered/exported (drawtext).
const List<String> kStarterStickerIds = [
  'star',
  'burst',
  'badge',
  'ring',
  'heart',
  'bolt',
  'arrow',
  'check',
  'cross',
  'plus',
  'diamond',
  'hexagon',
  'triangle',
  'sun',
  'moon',
  'cloud',
  'wave',
  'leaf',
  'sparkle',
  'banner',
  'bubble',
  'play',
  'pause',
  'lemon',
  'crown',
  'flower',
  'gem',
  'shield',
  'ribbon',
  'price-tag',
  'pin',
  'music-note',
  'camera',
  'gift',
  'balloon',
  'rainbow',
  'anchor',
  'house',
  'mountain',
  'octagon',
  'oval',
  'parallelogram',
  'pentagon',
  'rocket',
  'semicircle',
  'target',
  'trapezoid',
  'umbrella',
];

/// Own word-sticker ids (`stickers/word-<id>.json`), glyph-verified
/// in the bundled OFL fonts; drawn in preview, burned in export.
const List<String> kStarterWordStickerIds = [
  'sat-sri-akal',
  'mubarak',
  'viah',
  'shubh-pa',
  'dhannvaad',
  'sohna',
  'khushi',
  'bhangra',
  'shubh-hi',
  'vivah-hi',
  'badhai',
  'dhanyavaad',
  'wedding',
  'happy-birthday',
  'thank-you',
  'subscribe',
  'follow',
  'share',
  'new-video',
  'offer',
  'book-now',
  'welcome',
  'congrats',
  'best',
  'fresh-today',
  'game-day',
  'good-morning',
  'good-night',
  'happy-new-year',
  'lets-go',
  'live-music',
  'now-open',
  'shubh-din-hi',
  'shubh-din-pa',
  'travel-day',
  'well-done',
];

/// Own text-style preset ids (`text-styles/<id>.json`).
const List<String> kStarterTextStyleIds = [
  'punjabi-title',
  'wedding-names',
  'haldi-pop',
  'sangeet-pop-text',
  'reel-hook',
  'business-clean-text',
  'shop-offer-text',
  'lower-third-name',
  'birthday-pop',
  'vlog-title',
  'subtitle-clean',
  'hindi-title',
  'celebration-banner',
  'family-album',
  'fashion-look',
  'food-menu',
  'hindi-caption',
  'lesson-title',
  'music-stage',
  'nature-caption',
  'punjabi-caption',
  'sports-score',
  'tech-review',
  'travel-title',
];

String templateAssetPath(String id) => 'assets/starter/templates/$id.json';
String filterAssetPath(String id) => 'assets/starter/filters/$id.json';
String transitionAssetPath(String id) => 'assets/starter/transitions/$id.json';
String textStyleAssetPath(String id) => 'assets/starter/text-styles/$id.json';
String wordStickerAssetPath(String id) =>
    'assets/starter/stickers/word-$id.json';
String stickerShapeAssetPath(String id) => 'assets/starter/stickers/$id.svg';

/// Bundled licence manifest (byte-identical to the canonical pack).
const String starterManifestAssetPath = 'assets/starter/manifest.json';

Map<String, Object?> _decodeObject(String text, String what) {
  final decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw FormatException('$what is not a JSON object');
  }
  return decoded.cast<String, Object?>();
}

/// Parses one starter template document (K4 model validation).
assets.TemplateDef parseTemplateJson(String text) =>
    assets.TemplateDef.fromJson(_decodeObject(text, 'Template'));

/// Parses one starter filter document (K4 model validation).
assets.FilterPreset parseFilterJson(String text) =>
    assets.FilterPreset.fromJson(_decodeObject(text, 'Filter'));

/// Doc ids of one kind in the bundled manifest, display-order
/// prefix first ([preferred]), then the rest in manifest order.
/// Manifest-driven (slice D): adding pack assets needs no code
/// edit here, which is what lets the catalogue scale past the
/// starter set toward the owner-later 10,000+ templates.
Future<List<String>> _bundledDocIds(
  assets.AssetKind kind,
  String idPrefix,
  List<String> preferred, {
  AssetBundle? bundle,
  bool Function(assets.PackAsset asset)? where,
}) async {
  final manifest = await loadStarterManifest(bundle: bundle);
  final ids = <String>[
    for (final asset in manifest.ofKind(kind))
      if (where == null || where(asset))
        asset.id.startsWith(idPrefix)
            ? asset.id.substring(idPrefix.length)
            : asset.id,
  ];
  final known = ids.toSet();
  return [
    for (final id in preferred)
      if (known.contains(id)) id,
    for (final id in ids)
      if (!preferred.contains(id)) id,
  ];
}

/// Loads all bundled starter templates. Throws if any bundled
/// asset is missing/corrupt — the templates screen shows that
/// error instead of a fake list.
Future<List<assets.TemplateDef>> loadStarterTemplates({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  final ids = await _bundledDocIds(
    assets.AssetKind.template,
    'template-',
    kStarterTemplateIds,
    bundle: bundle,
  );
  return Future.wait([
    for (final id in ids)
      assetBundle.loadString(templateAssetPath(id)).then(parseTemplateJson),
  ]);
}

/// Loads all bundled starter filter presets.
Future<List<assets.FilterPreset>> loadStarterFilters({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  final ids = await _bundledDocIds(
    assets.AssetKind.filter,
    'filter-',
    kStarterFilterIds,
    bundle: bundle,
  );
  return Future.wait([
    for (final id in ids)
      assetBundle.loadString(filterAssetPath(id)).then(parseFilterJson),
  ]);
}

/// Parses one starter transition document (pack model validation).
assets.TransitionPreset parseTransitionJson(String text) =>
    assets.TransitionPreset.fromJson(_decodeObject(text, 'Transition'));

/// Parses one word-sticker document (pack model validation).
assets.WordSticker parseWordStickerJson(String text) =>
    assets.WordSticker.fromJson(_decodeObject(text, 'Word sticker'));

/// Parses one text-style document (pack model validation).
assets.TextStylePreset parseTextStyleJson(String text) =>
    assets.TextStylePreset.fromJson(_decodeObject(text, 'Text style'));

/// Loads all bundled starter transitions, in catalogue order.
Future<List<assets.TransitionPreset>> loadStarterTransitions({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  final ids = await _bundledDocIds(
    assets.AssetKind.transition,
    'transition-',
    kStarterTransitionIds,
    bundle: bundle,
  );
  return Future.wait([
    for (final id in ids)
      assetBundle.loadString(transitionAssetPath(id)).then(parseTransitionJson),
  ]);
}

/// Loads all bundled word stickers, in catalogue order.
Future<List<assets.WordSticker>> loadStarterWordStickers({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  final ids = await _bundledDocIds(
    assets.AssetKind.sticker,
    'sticker-word-',
    kStarterWordStickerIds,
    bundle: bundle,
    where: (asset) => asset.meta['format'] == 'word',
  );
  return Future.wait([
    for (final id in ids)
      assetBundle
          .loadString(wordStickerAssetPath(id))
          .then(parseWordStickerJson),
  ]);
}

/// Loads all bundled text-style presets, in catalogue order.
Future<List<assets.TextStylePreset>> loadStarterTextStyles({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  final ids = await _bundledDocIds(
    assets.AssetKind.textStyle,
    'text-style-',
    kStarterTextStyleIds,
    bundle: bundle,
  );
  return Future.wait([
    for (final id in ids)
      assetBundle.loadString(textStyleAssetPath(id)).then(parseTextStyleJson),
  ]);
}

/// Bundled SVG shape-sticker ids, manifest-driven (display-order
/// prefix first). The const [kStarterStickerIds] list remains the
/// synchronous fallback before the manifest loads.
Future<List<String>> loadStarterStickerShapeIds({AssetBundle? bundle}) =>
    _bundledDocIds(
      assets.AssetKind.sticker,
      'sticker-',
      kStarterStickerIds,
      bundle: bundle,
      where: (asset) => asset.meta['format'] == 'svg',
    );

/// Loads + validates the bundled licence manifest. Throws with the
/// full problem list when the pack is not shippable — callers show
/// that error instead of a fake count.
assets.AssetPackManifest? _starterManifestCache;

Future<assets.AssetPackManifest> loadStarterManifest({
  AssetBundle? bundle,
}) async {
  if (bundle == null && _starterManifestCache != null) {
    return _starterManifestCache!;
  }
  final assetBundle = bundle ?? rootBundle;
  final manifest = assets.AssetPackManifest.parse(
    await assetBundle.loadString(starterManifestAssetPath),
  );
  final problems = manifest.validate();
  if (problems.isNotEmpty) {
    throw FormatException(
      'Bundled asset pack manifest is invalid: ${problems.join('; ')}',
    );
  }
  if (bundle == null) _starterManifestCache = manifest;
  return manifest;
}

/// Canvas for a template ratio string (`9:16`, `16:9`, `1:1`, `4:5`,
/// or any `W:H` scaled to a 1080 short side).
core.CanvasSettings canvasForTemplate(assets.TemplateDef template) {
  switch (template.canvas) {
    case '9:16':
      return core.CanvasSettings.vertical9x16();
    case '16:9':
      return core.CanvasSettings.horizontal16x9();
    case '1:1':
      return core.CanvasSettings.square1x1();
    case '4:5':
      return core.CanvasSettings.portrait4x5();
    default:
      final parts = template.canvas.split(':');
      final w = int.parse(parts[0]);
      final h = int.parse(parts[1]);
      final scale = 1080 / (w < h ? w : h);
      return core.CanvasSettings.custom(
        (w * scale).round(),
        (h * scale).round(),
      );
  }
}

/// Instantiates [template] as a real, saveable draft project.
///
/// Slots become placeholder clips on the video track (no media yet —
/// the user imports into each slot; the slot's transition-in and the
/// template filter id are recorded in clip properties), and text
/// slots become sequential text clips. Nothing is faked: placeholder
/// clips carry `templatePlaceholder: true` and no mediaId, so export
/// cannot mistake them for real footage.
core.Project projectFromTemplate(
  assets.TemplateDef template, {
  required String id,
  required DateTime now,
  String? name,
}) {
  final utcNow = now.toUtc();
  var start = Duration.zero;
  final slotClips = <core.Clip>[];
  for (final slot in template.slots) {
    final duration = Duration(
      microseconds: (slot.durationSeconds * 1e6).round(),
    );
    slotClips.add(
      core.Clip(
        id: 'slot-${slot.index}',
        start: start,
        duration: duration,
        label: 'Slot ${slot.index + 1} — add media',
        properties: {
          'templateId': template.id,
          'templateSlot': slot.index,
          'templatePlaceholder': true,
          'transitionIn': slot.transitionIn,
          'filterId': template.filterId,
        },
      ),
    );
    start += duration;
  }
  final total = start;
  final textClips = <core.Clip>[];
  if (template.textSlots.isNotEmpty) {
    final each = Duration(
      microseconds: total.inMicroseconds ~/ template.textSlots.length,
    );
    for (var i = 0; i < template.textSlots.length; i++) {
      textClips.add(
        core.Clip(
          id: 'text-${template.textSlots[i]}',
          start: each * i,
          duration: i == template.textSlots.length - 1
              ? total - each * i
              : each,
          label: template.textSlots[i],
          text: template.textSlots[i],
          properties: {
            'templateId': template.id,
            'templateTextSlot': template.textSlots[i],
            if (template.textStyleId.isNotEmpty)
              'textStyleId': template.textStyleId,
          },
        ),
      );
    }
  }
  return core.Project(
    id: id,
    name: name ?? '${template.name} project',
    canvas: canvasForTemplate(template),
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'track-video',
          type: core.TrackType.video,
          name: 'Video',
          clips: slotClips,
        ),
        core.Track(
          id: 'track-text',
          type: core.TrackType.text,
          name: 'Text',
          clips: textClips,
        ),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
        ),
      ],
    ),
    createdAt: utcNow,
    modifiedAt: utcNow,
  );
}

/// A fresh empty project with the editor's standard three tracks.
core.Project newEmptyProject({
  required String id,
  required DateTime now,
  String name = 'Untitled project',
}) {
  final utcNow = now.toUtc();
  return core.Project(
    id: id,
    name: name,
    canvas: core.CanvasSettings.vertical9x16(),
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'track-video',
          type: core.TrackType.video,
          name: 'Video',
        ),
        core.Track(id: 'track-text', type: core.TrackType.text, name: 'Text'),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
        ),
      ],
    ),
    createdAt: utcNow,
    modifiedAt: utcNow,
  );
}
