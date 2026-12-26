import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;

/// K4 own starter-pack templates/filters, bundled with the app.
///
/// The canonical pack lives at repo-root `assets/starter/` (K4,
/// generated in-house, licence manifest there). The app bundles
/// byte-identical copies of the template + filter JSON under
/// `apps/tongcut/assets/starter/` so they ship inside the app;
/// `test/home_templates_photo_test.dart` asserts the copies match
/// the canonical pack byte for byte, so the two cannot drift
/// silently. Parsing/validation is the K4 model
/// ([assets.TemplateDef] / [assets.FilterPreset]) — no re-definition.
const List<String> kStarterTemplateIds = [
  'reel-quick-9x16',
  'story-day-9x16',
  'before-after-9x16',
  'vlog-wide-16x9',
  'travel-montage-16x9',
  'product-square-1x1',
  'portrait-4x5',
  'mono-memory-4x5',
];

const List<String> kStarterFilterIds = [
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
];

/// Own sticker ids from the K4 pack (`assets/starter/stickers/*.svg`).
/// The SVG artwork is not rendered by the photo screen yet; ids are
/// recorded in the photo session so the choice round-trips honestly.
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
];

String templateAssetPath(String id) => 'assets/starter/templates/$id.json';
String filterAssetPath(String id) => 'assets/starter/filters/$id.json';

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

/// Loads all bundled starter templates, in [kStarterTemplateIds]
/// order. Throws if any bundled asset is missing/corrupt — the
/// templates screen shows that error instead of a fake list.
Future<List<assets.TemplateDef>> loadStarterTemplates({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  return [
    for (final id in kStarterTemplateIds)
      parseTemplateJson(await assetBundle.loadString(templateAssetPath(id))),
  ];
}

/// Loads all bundled starter filter presets.
Future<List<assets.FilterPreset>> loadStarterFilters({
  AssetBundle? bundle,
}) async {
  final assetBundle = bundle ?? rootBundle;
  return [
    for (final id in kStarterFilterIds)
      parseFilterJson(await assetBundle.loadString(filterAssetPath(id))),
  ];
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
