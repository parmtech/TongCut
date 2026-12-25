/// Templates model (S16): save a project as a reusable template.
///
/// A template keeps the project's structure (timing, effects, text
/// styling, beauty settings) but replaces user media with placeholders
/// ([TemplateSlot]s) that a later user fills with their own clips.
/// Every bundled asset (music, sticker, font, filter…) carries an
/// [AssetLicence] record; a template whose assets lack licence records
/// or whose licences forbid commercial use / redistribution is not
/// publishable — [TemplateProject.publishProblems] says exactly why.
library;

import 'beauty_params.dart';

/// Kind of content a placeholder expects.
enum SlotKind { video, photo, audio, text }

/// Licence record for one asset bundled with (or referenced by) a
/// template. One record per asset, no exceptions.
class AssetLicence {
  const AssetLicence({
    required this.assetId,
    required this.licenceName,
    required this.source,
    required this.commercialUseAllowed,
    required this.redistributionAllowed,
    this.attribution,
    this.licenceUrl,
  });

  factory AssetLicence.fromJson(Map<String, Object?> json) => AssetLicence(
        assetId: json['assetId']! as String,
        licenceName: json['licenceName']! as String,
        source: json['source']! as String,
        commercialUseAllowed: json['commercialUseAllowed']! as bool,
        redistributionAllowed: json['redistributionAllowed']! as bool,
        attribution: json['attribution'] as String?,
        licenceUrl: json['licenceUrl'] as String?,
      );

  final String assetId;

  /// e.g. `Apache-2.0`, `MIT`, `CC0-1.0`, `CC-BY-4.0`, or a named
  /// commercial licence the project actually holds.
  final String licenceName;

  /// Where the asset came from (author / library / own creation).
  final String source;

  final bool commercialUseAllowed;

  /// Whether the asset may ship inside templates other users download.
  final bool redistributionAllowed;

  /// Required credit text, when the licence demands attribution.
  final String? attribution;

  final String? licenceUrl;

  bool get isPublishable => commercialUseAllowed && redistributionAllowed;

  Map<String, Object?> toJson() => <String, Object?>{
        'assetId': assetId,
        'licenceName': licenceName,
        'source': source,
        'commercialUseAllowed': commercialUseAllowed,
        'redistributionAllowed': redistributionAllowed,
        'attribution': attribution,
        'licenceUrl': licenceUrl,
      };

  @override
  bool operator ==(Object other) =>
      other is AssetLicence &&
      assetId == other.assetId &&
      licenceName == other.licenceName &&
      source == other.source &&
      commercialUseAllowed == other.commercialUseAllowed &&
      redistributionAllowed == other.redistributionAllowed &&
      attribution == other.attribution &&
      licenceUrl == other.licenceUrl;

  @override
  int get hashCode => Object.hash(assetId, licenceName, source,
      commercialUseAllowed, redistributionAllowed, attribution, licenceUrl);
}

/// A placeholder in a template: where user media/text goes, and the
/// constraints the replacement must satisfy.
class TemplateSlot {
  const TemplateSlot({
    required this.id,
    required this.kind,
    required this.startMs,
    required this.durationMs,
    this.required = true,
    this.aspectWidth,
    this.aspectHeight,
    this.minDurationMs,
    this.maxDurationMs,
    this.defaultText,
    this.hint,
  })  : assert(durationMs > 0),
        assert(startMs >= 0);

  factory TemplateSlot.fromJson(Map<String, Object?> json) => TemplateSlot(
        id: json['id']! as String,
        kind: SlotKind.values.byName(json['kind']! as String),
        startMs: (json['startMs']! as num).toInt(),
        durationMs: (json['durationMs']! as num).toInt(),
        required: (json['required'] as bool?) ?? true,
        aspectWidth: (json['aspectWidth'] as num?)?.toInt(),
        aspectHeight: (json['aspectHeight'] as num?)?.toInt(),
        minDurationMs: (json['minDurationMs'] as num?)?.toInt(),
        maxDurationMs: (json['maxDurationMs'] as num?)?.toInt(),
        defaultText: json['defaultText'] as String?,
        hint: json['hint'] as String?,
      );

  final String id;
  final SlotKind kind;
  final int startMs;
  final int durationMs;
  final bool required;

  /// Preferred crop aspect for media slots, e.g. 9x16. Null = any.
  final int? aspectWidth;
  final int? aspectHeight;

  final int? minDurationMs;
  final int? maxDurationMs;

  /// Pre-filled text for [SlotKind.text] slots.
  final String? defaultText;

  /// Guidance shown to the user filling the slot ("close-up clip").
  final String? hint;

  int get endMs => startMs + durationMs;

  /// Problems with a candidate replacement, empty when acceptable.
  /// [candidateDurationMs] is null for text/photo stills.
  List<String> checkCandidate({int? candidateDurationMs}) {
    final problems = <String>[];
    if (candidateDurationMs != null) {
      if (minDurationMs != null && candidateDurationMs < minDurationMs!) {
        problems.add(
            'slot $id needs at least ${minDurationMs}ms, got ${candidateDurationMs}ms');
      }
      if (maxDurationMs != null && candidateDurationMs > maxDurationMs!) {
        problems.add(
            'slot $id allows at most ${maxDurationMs}ms, got ${candidateDurationMs}ms');
      }
    }
    return problems;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'kind': kind.name,
        'startMs': startMs,
        'durationMs': durationMs,
        'required': required,
        'aspectWidth': aspectWidth,
        'aspectHeight': aspectHeight,
        'minDurationMs': minDurationMs,
        'maxDurationMs': maxDurationMs,
        'defaultText': defaultText,
        'hint': hint,
      };

  @override
  bool operator ==(Object other) =>
      other is TemplateSlot &&
      id == other.id &&
      kind == other.kind &&
      startMs == other.startMs &&
      durationMs == other.durationMs &&
      required == other.required &&
      aspectWidth == other.aspectWidth &&
      aspectHeight == other.aspectHeight &&
      minDurationMs == other.minDurationMs &&
      maxDurationMs == other.maxDurationMs &&
      defaultText == other.defaultText &&
      hint == other.hint;

  @override
  int get hashCode => Object.hash(
      id,
      kind,
      startMs,
      durationMs,
      required,
      aspectWidth,
      aspectHeight,
      minDurationMs,
      maxDurationMs,
      defaultText,
      hint);
}

/// Minimal snapshot of a project clip, enough to derive a template.
/// The editor layer maps its real timeline into these.
class ProjectClipSnapshot {
  const ProjectClipSnapshot({
    required this.id,
    required this.kind,
    required this.startMs,
    required this.durationMs,
    this.isUserMedia = true,
    this.assetId,
    this.text,
  });

  final String id;
  final SlotKind kind;
  final int startMs;
  final int durationMs;

  /// True for the creator's own footage (becomes a placeholder);
  /// false for bundled assets (stay, but need a licence record).
  final bool isUserMedia;

  /// Bundled asset id when [isUserMedia] is false.
  final String? assetId;

  final String? text;
}

/// A reusable template derived from a project.
class TemplateProject {
  TemplateProject({
    required this.id,
    required this.name,
    required this.canvasWidth,
    required this.canvasHeight,
    required List<TemplateSlot> slots,
    required List<AssetLicence> licences,
    this.beauty,
    this.description,
  })  : slots = List<TemplateSlot>.unmodifiable(slots),
        licences = List<AssetLicence>.unmodifiable(licences) {
    final ids = <String>{};
    for (final slot in this.slots) {
      if (!ids.add(slot.id)) {
        throw ArgumentError.value(slot.id, 'slots', 'duplicate slot id');
      }
    }
    final licenceIds = <String>{};
    for (final licence in this.licences) {
      if (!licenceIds.add(licence.assetId)) {
        throw ArgumentError.value(
            licence.assetId, 'licences', 'duplicate licence record');
      }
    }
  }

  /// Save a project as a template: user-media clips become placeholders
  /// (timing preserved), bundled assets stay and must be covered by
  /// [licences], text clips become editable text slots.
  factory TemplateProject.fromProject({
    required String id,
    required String name,
    required int canvasWidth,
    required int canvasHeight,
    required List<ProjectClipSnapshot> clips,
    required List<AssetLicence> licences,
    BeautySettings? beauty,
    String? description,
  }) {
    final slots = <TemplateSlot>[];
    for (final clip in clips) {
      if (clip.isUserMedia || clip.kind == SlotKind.text) {
        slots.add(TemplateSlot(
          id: clip.id,
          kind: clip.kind,
          startMs: clip.startMs,
          durationMs: clip.durationMs,
          aspectWidth: canvasWidth,
          aspectHeight: canvasHeight,
          minDurationMs: clip.kind == SlotKind.video ? clip.durationMs : null,
          defaultText: clip.kind == SlotKind.text ? clip.text : null,
        ));
      }
    }
    return TemplateProject(
      id: id,
      name: name,
      canvasWidth: canvasWidth,
      canvasHeight: canvasHeight,
      slots: slots,
      licences: licences,
      beauty: beauty,
      description: description,
    );
  }

  factory TemplateProject.fromJson(Map<String, Object?> json) =>
      TemplateProject(
        id: json['id']! as String,
        name: json['name']! as String,
        canvasWidth: (json['canvasWidth']! as num).toInt(),
        canvasHeight: (json['canvasHeight']! as num).toInt(),
        slots: (json['slots']! as List<Object?>)
            .map((s) => TemplateSlot.fromJson(s! as Map<String, Object?>))
            .toList(),
        licences: (json['licences']! as List<Object?>)
            .map((l) => AssetLicence.fromJson(l! as Map<String, Object?>))
            .toList(),
        beauty: json['beauty'] == null
            ? null
            : BeautySettings.fromJson(json['beauty']! as Map<String, Object?>),
        description: json['description'] as String?,
      );

  final String id;
  final String name;
  final String? description;
  final int canvasWidth;
  final int canvasHeight;
  final List<TemplateSlot> slots;
  final List<AssetLicence> licences;

  /// Beauty look baked into the template, applied to filled slots.
  final BeautySettings? beauty;

  int get durationMs =>
      slots.fold(0, (max, s) => s.endMs > max ? s.endMs : max);

  List<TemplateSlot> get requiredSlots =>
      slots.where((s) => s.required).toList(growable: false);

  AssetLicence? licenceFor(String assetId) {
    for (final licence in licences) {
      if (licence.assetId == assetId) return licence;
    }
    return null;
  }

  /// Why this template cannot be published/shared yet. [bundledAssetIds]
  /// is every non-user asset the template references; each needs a
  /// publishable licence record. Empty list = publishable.
  List<String> publishProblems(List<String> bundledAssetIds) {
    final problems = <String>[];
    if (slots.isEmpty) problems.add('template has no placeholders');
    for (final assetId in bundledAssetIds) {
      final licence = licenceFor(assetId);
      if (licence == null) {
        problems.add('asset $assetId has no licence record');
      } else if (!licence.commercialUseAllowed) {
        problems.add(
            'asset $assetId licence ${licence.licenceName} forbids commercial use');
      } else if (!licence.redistributionAllowed) {
        problems.add(
            'asset $assetId licence ${licence.licenceName} forbids redistribution');
      }
    }
    return problems;
  }

  bool isPublishable(List<String> bundledAssetIds) =>
      publishProblems(bundledAssetIds).isEmpty;

  /// Credit lines that must be shown for attributed assets.
  List<String> get requiredAttributions => licences
      .where((l) => l.attribution != null && l.attribution!.isNotEmpty)
      .map((l) => l.attribution!)
      .toList(growable: false);

  /// Fill the template with user content: slot id -> opaque media
  /// reference (or text). Returns problems instead of throwing so the
  /// UI can highlight every unfilled/invalid slot at once.
  ({Map<String, String> filled, List<String> problems}) instantiate(
    Map<String, String> fillings, {
    Map<String, int> candidateDurationsMs = const <String, int>{},
  }) {
    final problems = <String>[];
    final filled = <String, String>{};
    final known = slots.map((s) => s.id).toSet();
    for (final key in fillings.keys) {
      if (!known.contains(key)) problems.add('unknown slot $key');
    }
    for (final slot in slots) {
      final value = fillings[slot.id];
      if (value == null || value.isEmpty) {
        if (slot.required) {
          problems.add('required slot ${slot.id} is not filled');
        }
        continue;
      }
      problems.addAll(slot.checkCandidate(
          candidateDurationMs: candidateDurationsMs[slot.id]));
      filled[slot.id] = value;
    }
    return (filled: filled, problems: problems);
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'description': description,
        'canvasWidth': canvasWidth,
        'canvasHeight': canvasHeight,
        'slots': slots.map((s) => s.toJson()).toList(),
        'licences': licences.map((l) => l.toJson()).toList(),
        'beauty': beauty?.toJson(),
      };
}
