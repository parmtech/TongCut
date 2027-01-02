import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import '../design/tokens.dart';
import '../editor/animated_sticker.dart' show clearAnimatedStickerCache;
import '../editor/export_dialog.dart';
import '../editor/svg_sticker.dart' show clearSvgStickerCache;
import '../home/drafts_directory.dart' show defaultNativeBridge;
import '../home/library_packs.dart';
import '../home/template_catalog.dart' show loadStarterManifest;
import '../l10n/app_locale.dart';
import '../settings/app_settings.dart';
import '../settings/crash_reports.dart';
import '../share/share_sheet.dart';

/// Real Settings screen: language (EN/PA/HI), export defaults,
/// proxy editing, autosave, storage/cache, accessibility,
/// privacy and about/licences. Every control writes through
/// [AppSettingsController] / [AppLocaleController] and persists;
/// Labels come from the full EN/PA/HI catalog (slice 13, no
/// English fallback); native-speaker review is still NOT RUN.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.localeController,
    required this.settingsController,
    this.draftsRoot,
    this.systemTemp,
    this.crashStore,
    this.shareService,
    this.libraryPackStore,
    this.packFilePicker,
  });

  final AppLocaleController localeController;
  final AppSettingsController settingsController;

  /// Drafts directory for the storage readout; null hides sizes
  /// that need it (cache clear then unavailable, said honestly).
  final Directory? draftsRoot;

  /// Injectable temp dir for cache tests.
  final Directory? systemTemp;

  /// Opt-in crash-report store (slice 14); null shows the
  /// unavailable note instead of controls.
  final CrashReportStore? crashStore;

  /// Share service for the explicit Share-report tap.
  final ShareService? shareService;

  /// Installed library-pack store (slice 16); null resolves beside
  /// [draftsRoot] (or the platform drafts directory).
  final LibraryPackStore? libraryPackStore;

  /// Injectable pack-file picker for tests; null uses the system
  /// file picker on Android/iOS and the path field elsewhere.
  final Future<String?> Function()? packFilePicker;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int? _draftsBytes;
  String? _crashNote;
  int? _cacheBytes;
  String? _storageNote;
  LibraryPackStore? _packStore;
  List<LibraryPackListing> _packListings = const [];
  String? _packNote;
  String? _packError;
  bool _packBusy = false;
  String? _bundledLibraryLine;
  final TextEditingController _packPathController = TextEditingController();
  final TextEditingController _packCodeController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _measureStorage();
    _loadPacks();
  }

  @override
  void dispose() {
    _packPathController.dispose();
    _packCodeController.dispose();
    super.dispose();
  }

  Future<LibraryPackStore> _resolvePackStore() async {
    final injected = widget.libraryPackStore;
    if (injected != null) return injected;
    final draftsRoot = widget.draftsRoot;
    if (draftsRoot != null) {
      return LibraryPackStore(
        Directory('${draftsRoot.parent.path}/library-packs'),
      );
    }
    return LibraryPackStore.resolve();
  }

  Future<void> _loadPacks() async {
    try {
      final manifest = await loadStarterManifest();
      if (mounted) {
        setState(() {
          _bundledLibraryLine = '${manifest.assets.length}|${manifest.version}';
        });
      }
    } on Object {
      // The bundled-library line is informational; pack controls
      // below still load and report their own errors.
    }
    try {
      final store = await _resolvePackStore();
      final listings = await store.listForSettings();
      if (!mounted) return;
      setState(() {
        _packStore = store;
        _packListings = listings;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _packError = '$e');
    }
  }

  Future<void> _importPack(String path) async {
    if (path.trim().isEmpty || _packBusy) return;
    setState(() {
      _packBusy = true;
      _packNote = null;
      _packError = null;
    });
    try {
      final store = _packStore ?? await _resolvePackStore();
      final pack = await store.importPackFile(path);
      clearSvgStickerCache();
      clearAnimatedStickerCache();
      final listings = await store.listForSettings();
      if (!mounted) return;
      setState(() {
        _packStore = store;
        _packListings = listings;
        _packNote =
            'installed|${pack.name}|${pack.version}|${pack.assets.length}';
      });
      _packPathController.clear();
    } on Object catch (e) {
      if (mounted) setState(() => _packError = '$e');
    } finally {
      if (mounted) setState(() => _packBusy = false);
    }
  }

  Future<void> _importPackCode(String text) async {
    if (text.trim().isEmpty || _packBusy) return;
    setState(() {
      _packBusy = true;
      _packNote = null;
      _packError = null;
    });
    try {
      final store = _packStore ?? await _resolvePackStore();
      final pack = await store.importPackShareCode(text);
      clearSvgStickerCache();
      clearAnimatedStickerCache();
      final listings = await store.listForSettings();
      if (!mounted) return;
      setState(() {
        _packStore = store;
        _packListings = listings;
        _packNote =
            'installed|${pack.name}|${pack.version}|${pack.assets.length}';
      });
      _packCodeController.clear();
    } on Object catch (e) {
      if (mounted) setState(() => _packError = '$e');
    } finally {
      if (mounted) setState(() => _packBusy = false);
    }
  }

  Future<void> _pickPackFile() async {
    final picker = widget.packFilePicker;
    String? path;
    if (picker != null) {
      path = await picker();
    } else {
      final bridge = defaultNativeBridge();
      if (bridge == null) {
        setState(() {
          _packError =
              'File picker is not available here; enter a pack file path.';
        });
        return;
      }
      final paths = await bridge.pickMedia(gallery: false);
      path = paths.isEmpty ? null : paths.first;
    }
    if (path != null && mounted) await _importPack(path);
  }

  Future<void> _uninstallPack(LibraryPackListing listing) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Uninstall pack?')),
        content: Text(
          context.t(
            'Templates, filters, music and other library items from "{0}" will be removed from TongCut. Projects you already made are not deleted.',
            [listing.pack?.name ?? listing.packId],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr(L10nKey.cancel)),
          ),
          FilledButton(
            key: Key('settings-pack-uninstall-confirm-${listing.packId}'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.t('Uninstall')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final store = _packStore ?? await _resolvePackStore();
      await store.uninstall(listing.packId);
      clearSvgStickerCache();
      clearAnimatedStickerCache();
      final listings = await store.listForSettings();
      if (!mounted) return;
      setState(() {
        _packStore = store;
        _packListings = listings;
        _packError = null;
        _packNote = 'uninstalled|${listing.pack?.name ?? listing.packId}';
      });
    } on Object catch (e) {
      if (mounted) setState(() => _packError = '$e');
    }
  }

  Widget _libraryPacksSection() {
    final bundled = _bundledLibraryLine?.split('|');
    return _section('Library packs', [
      if (bundled != null && bundled.length == 2)
        Text(
          context.t(
            'Bundled library: {0} own assets (pack {1}), ready offline.',
            [bundled[0], bundled[1]],
          ),
          key: const Key('settings-bundled-library'),
          style: TcType.caption,
        ),
      const SizedBox(height: TcSpacing.xs),
      Text(
        context.t(
          'Import a .tongcut-pack.json file you downloaded or copied to this device. Packs are checked (licence record, SHA-256, declarative assets only — no code) before anything is installed. There is no TongCut store or account; core editing never needs a pack.',
        ),
        style: TcType.caption,
      ),
      const SizedBox(height: TcSpacing.sm),
      TextField(
        key: const Key('settings-pack-path'),
        controller: _packPathController,
        decoration: InputDecoration(
          labelText: context.t('Pack file path'),
          hintText: '/home/you/packs/my-pack.tongcut-pack.json',
        ),
      ),
      const SizedBox(height: TcSpacing.sm),
      Wrap(
        spacing: TcSpacing.sm,
        children: [
          FilledButton.icon(
            key: const Key('settings-pack-import'),
            onPressed: _packBusy
                ? null
                : () => _importPack(_packPathController.text),
            icon: const Icon(Icons.file_open_outlined),
            label: Text(context.t('Import pack')),
          ),
          OutlinedButton.icon(
            key: const Key('settings-pack-pick'),
            onPressed: _packBusy ? null : _pickPackFile,
            icon: const Icon(Icons.folder_open_outlined),
            label: Text(context.t('Choose pack file')),
          ),
        ],
      ),
      const SizedBox(height: TcSpacing.md),
      Text(
        context.t(
          'Or paste a pack share code (QR lines from another device). TongCut never fetches packs from a URL or server — it stays offline with no account — so a pack arrives only as a file or code you chose. Codes are hash-checked before anything is installed.',
        ),
        style: TcType.caption,
      ),
      const SizedBox(height: TcSpacing.sm),
      TextField(
        key: const Key('settings-pack-code'),
        controller: _packCodeController,
        minLines: 2,
        maxLines: 5,
        decoration: InputDecoration(labelText: context.t('Pack share code')),
      ),
      const SizedBox(height: TcSpacing.sm),
      OutlinedButton.icon(
        key: const Key('settings-pack-code-import'),
        onPressed: _packBusy
            ? null
            : () => _importPackCode(_packCodeController.text),
        icon: const Icon(Icons.qr_code_2_outlined),
        label: Text(context.t('Import pack code')),
      ),
      const SizedBox(height: TcSpacing.md),
      Text(context.t('Installed packs'), style: TcType.label),
      if (_packListings.isEmpty)
        Text(
          context.t(
            'No library packs installed. The bundled library is ready offline.',
          ),
          key: const Key('settings-pack-empty'),
          style: TcType.caption,
        )
      else
        for (final listing in _packListings)
          ListTile(
            key: Key('settings-pack-${listing.packId}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.library_books_outlined),
            title: Text(listing.pack?.name ?? listing.packId),
            subtitle: Text(
              listing.error != null
                  ? context.tStrict(listing.error!)
                  : context.t('{0} assets · version {1} · {2}', [
                      listing.pack!.assets.length,
                      listing.pack!.version,
                      formatBytes(listing.pack!.totalBytes),
                    ]),
              style: TcType.caption,
            ),
            trailing: OutlinedButton(
              key: Key('settings-pack-uninstall-${listing.packId}'),
              onPressed: _packBusy ? null : () => _uninstallPack(listing),
              child: Text(context.t('Uninstall')),
            ),
          ),
      if (_packNote != null) ...[
        const SizedBox(height: TcSpacing.sm),
        Text(
          _packNote!.startsWith('installed|')
              ? context.t('Pack "{0}" version {1} installed ({2} assets).', [
                  _packNote!.split('|')[1],
                  _packNote!.split('|')[2],
                  _packNote!.split('|')[3],
                ])
              : context.t('Pack "{0}" uninstalled.', [
                  _packNote!.split('|')[1],
                ]),
          key: const Key('settings-pack-note'),
          style: TcType.caption,
        ),
      ],
      if (_packError != null) ...[
        const SizedBox(height: TcSpacing.sm),
        Text(
          context.tStrict(_packError!),
          key: const Key('settings-pack-error'),
          style: TcType.caption,
        ),
      ],
    ]);
  }

  void _measureStorage() {
    final root = widget.draftsRoot;
    if (root == null) return;
    _draftsBytes = directorySizeBytes(root);
    _cacheBytes = cacheSizeBytes(
      draftsRoot: root,
      systemTemp: widget.systemTemp,
    );
  }

  Future<void> _confirmClearCache() async {
    final root = widget.draftsRoot;
    if (root == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Clear cache?')),
        content: Text(
          context.t(
            'This deletes TongCut cache files only ({0}): generated proxy files, preview-audio renders, sample clips and installed caption fonts. Drafts, imported media, exports and settings are not touched. Proxies are regenerated when needed.',
            [formatBytes(_cacheBytes ?? 0)],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr(L10nKey.cancel)),
          ),
          FilledButton(
            key: const Key('settings-clear-cache-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.t('Clear cache')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final freed = clearCache(draftsRoot: root, systemTemp: widget.systemTemp);
    setState(() {
      _measureStorage();
      _storageNote = 'Cache cleared — freed ${formatBytes(freed)}.';
    });
  }

  Widget _section(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: TcSpacing.md),
    child: Padding(
      padding: const EdgeInsets.all(TcSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(context.tKnown(title), style: TcType.title),
          ),
          const SizedBox(height: TcSpacing.sm),
          ...children,
        ],
      ),
    ),
  );

  Widget _chips<T>({
    required List<T> values,
    required T selected,
    required String Function(T) text,
    required String Function(T) keyId,
    required ValueChanged<T> onPick,
  }) => Wrap(
    spacing: TcSpacing.xs,
    runSpacing: TcSpacing.xs,
    children: [
      for (final value in values)
        ChoiceChip(
          key: Key(keyId(value)),
          label: Text(text(value)),
          labelStyle: TextStyle(
            color: value == selected
                ? TcColors.onMatteLemon
                : TcColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
          selected: value == selected,
          onSelected: (_) => onPick(value),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.localeController,
        widget.settingsController,
      ]),
      builder: (context, _) {
        final strings = widget.localeController.strings;
        final settings = widget.settingsController.settings;
        final update = widget.settingsController.update;
        final textScale = MediaQuery.textScalerOf(context).scale(10) / 10;
        return Scaffold(
          key: const Key('settings-screen'),
          appBar: AppBar(
            title: Semantics(
              header: true,
              child: Text(strings[L10nKey.settings]),
            ),
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: ListView(
                padding: const EdgeInsets.all(TcSpacing.md),
                children: [
                  _section(strings[L10nKey.language], [
                    for (final locale in TongLocale.values)
                      ListTile(
                        key: Key('language-option-${locale.code}'),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          locale == widget.localeController.locale
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          color: TcColors.matteLemon,
                        ),
                        title: Text(
                          locale.nativeName,
                          style: TextStyle(
                            fontFamily: fontFamilyForLocale(locale),
                            fontFamilyFallback: fontFallbackForLocale(locale),
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: TcColors.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          '${locale.englishName} · ${locale.scriptName} · '
                          '${locale.languageTag}',
                          style: TcType.caption,
                        ),
                        selected: locale == widget.localeController.locale,
                        onTap: () => widget.localeController.setLocale(locale),
                      ),
                    Text(
                      context.t(
                        'Punjabi (Gurmukhi) and Hindi (Devanagari) strings come from TongCut\'s own catalog and render with the bundled Noto fonts. They still need a native-speaker review before release; labels without a catalog entry yet stay in English.',
                      ),
                      key: Key('language-honest-note'),
                      style: TcType.caption,
                    ),
                    if (widget.localeController.persistenceError != null)
                      Text(
                        widget.localeController.persistenceError!,
                        key: const Key('language-persistence-error'),
                        style: TcType.caption,
                      ),
                  ]),
                  _section('Export defaults', [
                    Text(context.t('Format'), style: TcType.label),
                    const SizedBox(height: TcSpacing.xs),
                    _chips<ExportFormatOption>(
                      values: exportFormatOptions,
                      selected: exportFormatOptions.firstWhere(
                        (f) => f.id == settings.exportFormatId,
                        orElse: () => exportFormatOptions.first,
                      ),
                      text: (f) => f.label,
                      keyId: (f) => 'settings-export-format-${f.id}',
                      onPick: (f) => update(
                        widget.settingsController.settings.copyWith(
                          exportFormatId: f.id,
                        ),
                      ),
                    ),
                    const SizedBox(height: TcSpacing.md),
                    Text(strings[L10nKey.resolution], style: TcType.label),
                    const SizedBox(height: TcSpacing.xs),
                    _chips<ResolutionTier>(
                      values: ResolutionTier.values,
                      selected: settings.exportTier,
                      text: (t) => t.label,
                      keyId: (t) => 'settings-export-tier-${t.label}',
                      onPick: (t) => update(
                        widget.settingsController.settings.copyWith(
                          exportTier: t,
                        ),
                      ),
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    Text(
                      context.t(
                        'Preselected when you open Export. You can still change format and resolution for each export; the encoder check still runs on this device.',
                      ),
                      style: TcType.caption,
                    ),
                  ]),
                  _section('Editing', [
                    // Slice D traversal: the switch node alone
                    // announced nothing (MergeSemantics did not
                    // merge it), so the tile carries an explicit
                    // toggled semantics node with its title.
                    Semantics(
                      toggled: settings.proxyEditing,
                      label: context.t('Proxy editing'),
                      onTap: () => update(
                        widget.settingsController.settings.copyWith(
                          proxyEditing: !settings.proxyEditing,
                        ),
                      ),
                      child: ExcludeSemantics(
                        child: SwitchListTile(
                          key: const Key('settings-proxy-toggle'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(context.t('Proxy editing')),
                          subtitle: Text(
                            context.t(
                              'Preview at half resolution, and large or 4K clips get a generated low-resolution proxy file in the cache for smoother playback. Export always uses the original media at full quality.',
                            ),
                            style: TcType.caption,
                          ),
                          value: settings.proxyEditing,
                          onChanged: (v) => update(
                            widget.settingsController.settings.copyWith(
                              proxyEditing: v,
                            ),
                          ),
                        ),
                      ),
                    ),
                    ListTile(
                      key: const Key('settings-import-mode'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.t('Imported media')),
                      subtitle: Text(
                        context.t(
                          'Link keeps the project referencing the original file (moving it needs a relink). Copy stores media in TongCut project storage. The import dialog can override per import; gallery/Files picker imports are always copies.',
                        ),
                        style: TcType.caption,
                      ),
                    ),
                    Wrap(
                      spacing: TcSpacing.xs,
                      children: [
                        ChoiceChip(
                          key: const Key('settings-import-linked'),
                          label: Text(context.t('Link original')),
                          selected: !settings.importCopiesMedia,
                          onSelected: (_) => update(
                            widget.settingsController.settings.copyWith(
                              importMode: 'linked',
                            ),
                          ),
                        ),
                        ChoiceChip(
                          key: const Key('settings-import-copied'),
                          label: Text(context.t('Copy into project')),
                          selected: settings.importCopiesMedia,
                          onSelected: (_) => update(
                            widget.settingsController.settings.copyWith(
                              importMode: 'copied',
                            ),
                          ),
                        ),
                      ],
                    ),
                    // Slice D traversal: the switch node alone
                    // announced nothing (MergeSemantics did not
                    // merge it), so the tile carries an explicit
                    // toggled semantics node with its title.
                    Semantics(
                      toggled: settings.autosave,
                      label: context.t('Autosave'),
                      onTap: () => update(
                        widget.settingsController.settings.copyWith(
                          autosave: !settings.autosave,
                        ),
                      ),
                      child: ExcludeSemantics(
                        child: SwitchListTile(
                          key: const Key('settings-autosave-toggle'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(context.t('Autosave')),
                          subtitle: Text(
                            context.t(
                              'Save a recovery snapshot while you edit. Turning this off still saves your draft when you leave the editor.',
                            ),
                            style: TcType.caption,
                          ),
                          value: settings.autosave,
                          onChanged: (v) => update(
                            widget.settingsController.settings.copyWith(
                              autosave: v,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]),
                  _section('Storage', [
                    if (widget.draftsRoot == null)
                      Text(
                        context.t(
                          'Storage sizes are unavailable until your drafts folder is open.',
                        ),
                        key: Key('settings-storage-unavailable'),
                        style: TcType.caption,
                      )
                    else ...[
                      ListTile(
                        key: const Key('settings-drafts-size'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(context.t('Drafts & photo sessions')),
                        trailing: Text(formatBytes(_draftsBytes ?? 0)),
                      ),
                      ListTile(
                        key: const Key('settings-cache-size'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.cached_outlined),
                        title: Text(context.t('Cache')),
                        subtitle: Text(
                          context.t(
                            'Generated proxy files, preview renders, sample clips, caption fonts. Safe to clear; proxies regenerate when needed.',
                          ),
                          style: TcType.caption,
                        ),
                        trailing: Text(formatBytes(_cacheBytes ?? 0)),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          key: const Key('settings-clear-cache'),
                          onPressed: (_cacheBytes ?? 0) == 0
                              ? null
                              : _confirmClearCache,
                          icon: const Icon(Icons.delete_outline),
                          label: Text(context.t('Clear cache')),
                        ),
                      ),
                    ],
                    if (_storageNote != null) ...[
                      const SizedBox(height: TcSpacing.sm),
                      Text(
                        _storageNote!,
                        key: const Key('settings-storage-note'),
                        style: TcType.caption,
                      ),
                    ],
                  ]),
                  _libraryPacksSection(),
                  _section('Accessibility', [
                    // Slice D traversal: the switch node alone
                    // announced nothing (MergeSemantics did not
                    // merge it), so the tile carries an explicit
                    // toggled semantics node with its title.
                    Semantics(
                      toggled: settings.respectLargeText,
                      label: context.t('Respect system large text'),
                      onTap: () => update(
                        widget.settingsController.settings.copyWith(
                          respectLargeText: !settings.respectLargeText,
                        ),
                      ),
                      child: ExcludeSemantics(
                        child: SwitchListTile(
                          key: const Key('settings-large-text-toggle'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(context.t('Respect system large text')),
                          subtitle: Text(
                            context.t(
                              'Follow your device text-size setting (currently {0}%). Turn off to keep TongCut text at standard size. Screen-reader traversal on real devices is not verified yet.',
                              [(textScale * 100).round()],
                            ),
                            style: TcType.caption,
                          ),
                          value: settings.respectLargeText,
                          onChanged: (v) => update(
                            widget.settingsController.settings.copyWith(
                              respectLargeText: v,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]),
                  _section('Privacy', [
                    ListTile(
                      key: Key('settings-privacy-offline'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.cloud_off_outlined),
                      title: Text(context.t('Offline, no account, no upload')),
                      subtitle: Text(
                        context.t(
                          'Editing, beauty and export happen on this device. TongCut does not upload your photos or videos, needs no account, and adds no watermark. AI features are not included. Beauty face detection uses Google MediaPipe on-device; MediaPipe may send Google usage/performance metrics about its API (never your images) and TongCut cannot switch that off inside MediaPipe, so on Android and macOS the app ships without network permission for it.',
                        ),
                        style: TcType.caption,
                      ),
                    ),
                    // Slice D traversal: the switch node alone
                    // announced nothing (MergeSemantics did not
                    // merge it), so the tile carries an explicit
                    // toggled semantics node with its title.
                    Semantics(
                      toggled: settings.crashReporting,
                      label: context.t('Save crash reports on this device'),
                      onTap: widget.crashStore == null
                          ? null
                          : () => update(
                              widget.settingsController.settings.copyWith(
                                crashReporting: !settings.crashReporting,
                              ),
                            ),
                      child: ExcludeSemantics(
                        child: SwitchListTile(
                          key: const Key('settings-crash-toggle'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            context.t('Save crash reports on this device'),
                          ),
                          subtitle: Text(
                            context.t(
                              'Off by default. When on, TongCut saves a redacted crash log on this device only (paths and media names removed). There is no upload — a report is shared only when you tap Share report.',
                            ),
                            style: TcType.caption,
                          ),
                          value: settings.crashReporting,
                          onChanged: widget.crashStore == null
                              ? null
                              : (v) => update(
                                  widget.settingsController.settings.copyWith(
                                    crashReporting: v,
                                  ),
                                ),
                        ),
                      ),
                    ),
                    if (widget.crashStore == null)
                      Text(
                        context.t(
                          'Crash report storage is unavailable until your drafts folder is open.',
                        ),
                        key: const Key('settings-crash-unavailable'),
                        style: TcType.caption,
                      )
                    else
                      AnimatedBuilder(
                        animation: widget.crashStore!,
                        builder: (context, _) {
                          final store = widget.crashStore!;
                          final count = store.count;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                count == 0
                                    ? context.t('No crash reports saved.')
                                    : context.t('Saved crash reports: {0}', [
                                        count,
                                      ]),
                                key: const Key('settings-crash-count'),
                                style: TcType.caption,
                              ),
                              if (count > 0)
                                Text(
                                  context.t(
                                    'Distinct crashes: {0} (seen {1} times in total).',
                                    [
                                      store.groups().length,
                                      store.totalOccurrences,
                                    ],
                                  ),
                                  key: const Key('settings-crash-groups'),
                                  style: TcType.caption,
                                ),
                              Wrap(
                                spacing: TcSpacing.xs,
                                children: [
                                  OutlinedButton(
                                    key: const Key('settings-crash-view'),
                                    onPressed: count == 0
                                        ? null
                                        : () => showCrashReportDialog(
                                            context,
                                            store,
                                            shareService: widget.shareService,
                                          ),
                                    child: Text(context.t('View report')),
                                  ),
                                  OutlinedButton(
                                    key: const Key('settings-crash-share'),
                                    onPressed: count == 0
                                        ? null
                                        : () async {
                                            final report = store.latest;
                                            if (report == null) return;
                                            final file = store.exportTextFile(
                                              report,
                                            );
                                            if (file == null) return;
                                            final service =
                                                widget.shareService ??
                                                PlatformShareService();
                                            await service.shareFile(
                                              file.path,
                                              subject: 'TongCut crash report',
                                            );
                                          },
                                    child: Text(context.t('Share report')),
                                  ),
                                  OutlinedButton(
                                    key: const Key('settings-crash-delete'),
                                    onPressed: count == 0
                                        ? null
                                        : () {
                                            store.deleteAll();
                                            setState(
                                              () => _crashNote = 'deleted',
                                            );
                                          },
                                    child: Text(context.t('Delete reports')),
                                  ),
                                ],
                              ),
                              if (_crashNote != null)
                                Text(
                                  context.t('Crash reports deleted.'),
                                  key: const Key('settings-crash-note'),
                                  style: TcType.caption,
                                ),
                            ],
                          );
                        },
                      ),
                  ]),
                  _section('About', [
                    ListTile(
                      key: const Key('settings-about-version'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(
                        Icons.movie_creation,
                        color: TcColors.matteLemon,
                      ),
                      title: Text(context.t('TongCut')),
                      subtitle: Text(
                        context.t(
                          'Version {0} · offline premium video editor, own code and assets.',
                          [kTongCutVersion],
                        ),
                        style: TcType.caption,
                      ),
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    Text(
                      context.t('Open-source licences'),
                      style: TcType.label,
                    ),
                    for (final notice in kLicenceNotices)
                      ExpansionTile(
                        key: Key('settings-licence-${notice.name}'),
                        tilePadding: EdgeInsets.zero,
                        title: Text(notice.name),
                        subtitle: Text(notice.licence, style: TcType.caption),
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                bottom: TcSpacing.sm,
                              ),
                              child: Text(notice.detail, style: TcType.caption),
                            ),
                          ),
                        ],
                      ),
                  ]),
                  if (widget.settingsController.persistenceError != null)
                    Text(
                      context.tStrict(
                        widget.settingsController.persistenceError!,
                      ),
                      key: const Key('settings-persistence-error'),
                      style: TcType.caption,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
