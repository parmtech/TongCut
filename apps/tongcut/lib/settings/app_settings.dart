import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// Real app settings (Settings slice): export defaults, proxy
/// editing, autosave, large-text respect — persisted in the same
/// `tongcut-settings.json` the language choice uses, merged key by
/// key so neither writer erases the other. Language itself stays
/// owned by `AppLocaleController` (`languageTag` key).
///
/// Proxy editing: preview descriptor at half scale plus, for
/// large/4K sources, a generated proxy file in the cache that
/// preview reads once ready (lib/preview/proxy_media.dart);
/// export always uses the original media.
/// Autosave off stops the debounced autosave snapshots; the
/// explicit save when leaving the editor still happens.

/// App version shown in About. Must match `version:` in
/// apps/tongcut/pubspec.yaml (a test asserts this).
const kTongCutVersion = '1.0.0+1';

class AppSettings {
  const AppSettings({
    this.exportTier = ResolutionTier.p720,
    this.exportFormatId = 'mp4-h264',
    this.proxyEditing = true,
    this.autosave = true,
    this.respectLargeText = true,
    this.importMode = 'linked',
    this.crashReporting = false,
  });

  /// Default resolution tier preselected in the export dialog.
  final ResolutionTier exportTier;

  /// Default format id (see exportFormatOptions) preselected in
  /// the export dialog. Unknown ids fall back to the first option
  /// at the dialog, never crash.
  final String exportFormatId;

  /// Proxy editing when on: half-scale preview descriptor and
  /// generated proxy files for large/4K sources. Off: full-canvas
  /// preview from the originals. Export always original.
  final bool proxyEditing;

  /// Debounced autosave snapshots while editing.
  final bool autosave;

  /// Follow the OS large-text / text-scale setting. When off the
  /// app renders at 1.0 scale (the user's explicit choice).
  final bool respectLargeText;

  /// Remembered media import choice (slice 11): `linked`
  /// (project references the original file; moving it breaks
  /// the link until relinked) or `copied` (TongCut copies
  /// media into app/project storage at import). The import
  /// dialog can override per import. Picker imports on
  /// Android/iOS are always copies (the system picker hands
  /// TongCut a copy; there is no original path to link).
  final String importMode;

  bool get importCopiesMedia => importMode == 'copied';

  /// Opt-in crash capture (slice 14): OFF by default. When on,
  /// uncaught errors are saved to a redacted local log only —
  /// there is no upload endpoint; a report leaves the device
  /// only via the user's explicit Share tap.
  final bool crashReporting;

  AppSettings copyWith({
    ResolutionTier? exportTier,
    String? exportFormatId,
    bool? proxyEditing,
    bool? autosave,
    bool? respectLargeText,
    String? importMode,
    bool? crashReporting,
  }) => AppSettings(
    exportTier: exportTier ?? this.exportTier,
    exportFormatId: exportFormatId ?? this.exportFormatId,
    proxyEditing: proxyEditing ?? this.proxyEditing,
    autosave: autosave ?? this.autosave,
    respectLargeText: respectLargeText ?? this.respectLargeText,
    importMode: importMode ?? this.importMode,
    crashReporting: crashReporting ?? this.crashReporting,
  );

  Map<String, Object?> toJson() => {
    'exportTier': exportTier.name,
    'exportFormatId': exportFormatId,
    'proxyEditing': proxyEditing,
    'autosave': autosave,
    'respectLargeText': respectLargeText,
    'importMode': importMode,
    'crashReporting': crashReporting,
  };

  /// Tolerant parse: missing/wrong-typed/unknown values fall back
  /// to defaults field by field, so an old or hand-edited file
  /// never blocks startup.
  factory AppSettings.fromJson(Map<dynamic, dynamic> json) {
    ResolutionTier tier = ResolutionTier.p720;
    for (final candidate in ResolutionTier.values) {
      if (candidate.name == json['exportTier']) tier = candidate;
    }
    bool flag(String key, bool fallback) =>
        json[key] is bool ? json[key] as bool : fallback;
    final format = json['exportFormatId'];
    return AppSettings(
      exportTier: tier,
      exportFormatId: format is String && format.isNotEmpty
          ? format
          : 'mp4-h264',
      proxyEditing: flag('proxyEditing', true),
      autosave: flag('autosave', true),
      respectLargeText: flag('respectLargeText', true),
      importMode: json['importMode'] == 'copied' ? 'copied' : 'linked',
      crashReporting: flag('crashReporting', false),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.exportTier == exportTier &&
      other.exportFormatId == exportFormatId &&
      other.proxyEditing == proxyEditing &&
      other.autosave == autosave &&
      other.respectLargeText == respectLargeText &&
      other.importMode == importMode &&
      other.crashReporting == crashReporting;

  @override
  int get hashCode => Object.hash(
    exportTier,
    exportFormatId,
    proxyEditing,
    autosave,
    respectLargeText,
    importMode,
    crashReporting,
  );
}

/// Reads the whole settings JSON object, or {} when absent/corrupt.
Map<String, Object?> readSettingsJson(File file) {
  try {
    if (!file.existsSync()) return {};
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) return {};
    return {for (final e in decoded.entries) '${e.key}': e.value};
  } on Object {
    return {};
  }
}

/// Merges [updates] into the settings file atomically
/// (write-then-rename), preserving keys owned by other writers
/// (e.g. `languageTag`). Throws on IO failure; callers surface it.
void mergeSettingsJson(File file, Map<String, Object?> updates) {
  final merged = {...readSettingsJson(file), ...updates};
  file.parent.createSync(recursive: true);
  final temp = File('${file.path}.tmp');
  temp.writeAsStringSync(jsonEncode(merged), flush: true);
  temp.renameSync(file.path);
}

/// Live settings state. Persists every change when [settingsFile]
/// is given; a failed write keeps the in-session value and records
/// [persistenceError] for the screen to show — never silent.
class AppSettingsController extends ChangeNotifier {
  AppSettingsController({
    AppSettings initial = const AppSettings(),
    this.settingsFile,
  }) : _settings = initial;

  final File? settingsFile;
  AppSettings _settings;
  AppSettings get settings => _settings;

  String? _persistenceError;
  String? get persistenceError => _persistenceError;

  static AppSettings readSaved(File file) =>
      AppSettings.fromJson(readSettingsJson(file));

  void update(AppSettings next) {
    if (next == _settings && _persistenceError == null) return;
    _settings = next;
    final file = settingsFile;
    if (file != null) {
      try {
        mergeSettingsJson(file, next.toJson());
        _persistenceError = null;
      } on Object catch (e) {
        _persistenceError =
            'Setting applied for this session, but saving it failed: $e';
      }
    }
    notifyListeners();
  }
}

/// Makes the [AppSettingsController] available to the tree.
class TongCutSettingsScope extends InheritedNotifier<AppSettingsController> {
  const TongCutSettingsScope({
    super.key,
    required AppSettingsController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppSettingsController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<TongCutSettingsScope>()
      ?.notifier;
}

extension TongCutSettingsContext on BuildContext {
  /// Current settings (defaults outside the app shell, e.g. an
  /// isolated screen in a widget test).
  AppSettings get appSettings =>
      TongCutSettingsScope.maybeOf(this)?.settings ?? const AppSettings();
}

/// Human byte size, e.g. `0 B`, `12.3 KB`, `1.20 GB`.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = units.first;
  for (final next in units.skip(1)) {
    if (value < 1024) break;
    value /= 1024;
    unit = next;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} $unit';
}

/// Total size of [dir] recursively (0 when absent). Unreadable
/// entries are skipped, not fatal.
int directorySizeBytes(Directory dir) {
  if (!dir.existsSync()) return 0;
  var total = 0;
  try {
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += entity.lengthSync();
        } on Object {
          // Vanished mid-scan; skip.
        }
      }
    }
  } on Object {
    // Partial total is still the honest best effort.
  }
  return total;
}

/// Cache locations TongCut itself creates and may clear: the
/// app cache dir beside drafts (`<drafts-parent>/cache`, which
/// holds the generated proxies under `cache/proxies`) and
/// TongCut's own temp artefacts (including the temp proxy-cache
/// fallback). Drafts, imports, exports and the settings file are
/// user data and are NEVER in this list.
List<FileSystemEntity> cacheEntries({
  required Directory draftsRoot,
  Directory? systemTemp,
}) {
  final entries = <FileSystemEntity>[];
  final cacheDir = Directory('${draftsRoot.parent.path}/cache');
  if (cacheDir.existsSync()) entries.add(cacheDir);
  final temp = systemTemp ?? Directory.systemTemp;
  if (temp.existsSync()) {
    try {
      for (final entity in temp.listSync(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (name.startsWith('tongcut-preview-audio-') ||
            name.startsWith('tongcut-sample-') ||
            name == 'tongcut-fonts' ||
            name == 'tongcut-proxy-cache') {
          entries.add(entity);
        }
      }
    } on Object {
      // Temp listing is best-effort.
    }
  }
  return entries;
}

int cacheSizeBytes({required Directory draftsRoot, Directory? systemTemp}) {
  var total = 0;
  for (final entry in cacheEntries(
    draftsRoot: draftsRoot,
    systemTemp: systemTemp,
  )) {
    total += entry is Directory
        ? directorySizeBytes(entry)
        : (entry as File).lengthSync();
  }
  return total;
}

/// Deletes only [cacheEntries]; returns bytes freed (measured
/// before deletion). Failures on individual entries are skipped
/// and not counted as freed.
int clearCache({required Directory draftsRoot, Directory? systemTemp}) {
  var freed = 0;
  for (final entry in cacheEntries(
    draftsRoot: draftsRoot,
    systemTemp: systemTemp,
  )) {
    final size = entry is Directory
        ? directorySizeBytes(entry)
        : (entry as File).lengthSync();
    try {
      entry.deleteSync(recursive: true);
      freed += size;
    } on Object {
      // Locked/in-use cache file: leave it, don't claim it freed.
    }
  }
  return freed;
}

/// One open-source licence / notice shown in About.
class LicenceNotice {
  const LicenceNotice(this.name, this.licence, this.detail);
  final String name;
  final String licence;
  final String detail;
}

/// Notices for what actually ships in the app. Full texts: font
/// OFL files are bundled in-app (`assets/fonts/licenses/`), the
/// FFmpeg LGPL notices ship with the bundled FFmpeg builds, the
/// MediaPipe model notices + Apache-2.0 text ship in
/// `assets/mediapipe/licences/`, and docs/LICENCES.md is the
/// repo record.
const kLicenceNotices = <LicenceNotice>[
  LicenceNotice(
    'TongCut',
    'MIT License',
    'TongCut\'s own code and starter assets. Copyright (c) 2026 '
        'TongCut contributors. Full text in the repository LICENSE.',
  ),
  LicenceNotice(
    'FFmpeg',
    'LGPL-2.1-or-later (LGPL configuration)',
    'Media decode/encode/export. Built without --enable-gpl or '
        '--enable-nonfree; GPL encoders (libx264/libx265) are not '
        'used. Licence text and copyright notices ship with the '
        'bundled FFmpeg builds; corresponding source and build '
        'scripts are recorded in the repository (native/ffmpeg).',
  ),
  LicenceNotice(
    'Noto Sans, Noto Sans Gurmukhi, Noto Sans Devanagari',
    'SIL Open Font License 1.1',
    'Bundled UI and caption fonts. Full OFL texts are bundled in '
        'the app under assets/fonts/licenses/.',
  ),
  LicenceNotice(
    'Bebas Neue',
    'SIL Open Font License 1.1',
    'Bundled display font for text/captions. Full OFL text is '
        'bundled in the app under assets/fonts/licenses/.',
  ),
  LicenceNotice(
    'MediaPipe Face Landmarker + mediapipe_vision',
    'Apache License 2.0 (code and model weights)',
    'On-device face landmark detection for beauty (owner-approved '
        '2026-12-29). Model: face_landmarker.task float16 v1 '
        '(BlazeFace + Face Mesh V2 + Blendshape V2), bundled at '
        'build time and verified by SHA-256; never downloaded at '
        'runtime. Full Apache-2.0 text and model notices ship in '
        'the app under assets/mediapipe/licences/. MediaPipe may '
        'send Google API usage/performance metrics (never your '
        'images); see Privacy above.',
  ),
  LicenceNotice(
    'Flutter / Dart',
    'BSD 3-Clause',
    'UI framework and language runtime (Google). Dart/Flutter '
        'package licences are recorded via pubspec.lock.',
  ),
];
