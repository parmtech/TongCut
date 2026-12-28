import 'package:tongcut_core/tongcut_core.dart' as core;

/// Template media-slot identification (slice 7).
///
/// Starter-pack templates and save-own templates instantiate slot
/// clips on the video track carrying `templateSlot` (index) and,
/// while empty, `templatePlaceholder: true` with no mediaId.
/// Filling a slot keeps `templateSlot`/`templateId` (so the slot
/// stays addressable for replace/trim/clear) and flips
/// `templatePlaceholder` to false. These helpers are the one
/// definition controller, sheet UI and export planner share.

/// True when [clip] is a template media slot (empty or filled).
bool isTemplateSlotClip(core.Clip clip) =>
    clip.properties['templateSlot'] is num ||
    clip.properties['templatePlaceholder'] == true;

/// Slot index recorded on [clip], or null for non-slots / legacy
/// placeholders without an index.
int? templateSlotIndex(core.Clip clip) {
  final raw = clip.properties['templateSlot'];
  return raw is num ? raw.toInt() : null;
}

/// True when the slot still needs the user's media.
bool isEmptyTemplateSlot(core.Clip clip) =>
    isTemplateSlotClip(clip) && clip.mediaId == null;

/// Display name: `Slot 2` (1-based), falling back to the clip label.
String templateSlotName(core.Clip clip) {
  final index = templateSlotIndex(clip);
  return index == null ? clip.label : 'Slot ${index + 1}';
}

/// All slot clips in [timeline] (any track), timeline order.
List<core.Clip> templateSlotClips(core.Timeline timeline) {
  final slots =
      <core.Clip>[
        for (final track in timeline.tracks)
          for (final clip in track.clips)
            if (isTemplateSlotClip(clip)) clip,
      ]..sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        if (byStart != 0) return byStart;
        return (templateSlotIndex(a) ?? 0).compareTo(templateSlotIndex(b) ?? 0);
      });
  return slots;
}
