import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

import '../design/tokens.dart';
import '../editor/export_dialog.dart';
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

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int? _draftsBytes;
  String? _crashNote;
  int? _cacheBytes;
  String? _storageNote;

  @override
  void initState() {
    super.initState();
    _measureStorage();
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
                    SwitchListTile(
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
                    SwitchListTile(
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
                  _section('Accessibility', [
                    SwitchListTile(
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
                  ]),
                  _section('Privacy', [
                    ListTile(
                      key: Key('settings-privacy-offline'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.cloud_off_outlined),
                      title: Text(context.t('Offline, no account, no upload')),
                      subtitle: Text(
                        context.t(
                          'Editing, beauty and export happen on this device. TongCut does not upload your photos or videos, needs no account, and adds no watermark. AI features are not included.',
                        ),
                        style: TcType.caption,
                      ),
                    ),
                    SwitchListTile(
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
