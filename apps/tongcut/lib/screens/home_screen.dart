import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_l10n/tongcut_l10n.dart';

import '../design/tokens.dart';
import '../editor/editor_controller.dart';
import '../editor/export_queue_store.dart';
import '../editor/music_library.dart';
import '../home/library_packs.dart' show loadLibraryMusic;
import '../home/draft_store.dart';
import '../home/drafts_directory.dart';
import '../home/template_catalog.dart';
import '../home/user_template.dart';
import '../l10n/app_locale.dart';
import '../settings/app_settings.dart';
import '../settings/crash_reports.dart';
import '../share/share_sheet.dart';
import 'editor_screen.dart';
import 'media_picker_screen.dart';
import 'photo_screen.dart';
import 'settings_screen.dart';
import 'templates_screen.dart';

/// Home screen (L2): real draft persistence, templates, photo entry.
///
/// Drafts are real `.tongcut` files in [DraftStore] (atomic explicit
/// saves + debounced autosave snapshots while the editor is open +
/// crash-recovery offers on launch). Templates come from the K4 own
/// starter pack; using one instantiates and saves a draft, then opens
/// it. Photo entry opens the photo-mode screen wired to the
/// tongcut_beauty model. Settings opens the real Settings screen
/// (language, export defaults, proxy, autosave, storage, about).
///
/// Drafts root (M2): on Android/iOS this is the app-support drafts
/// directory resolved through the platform channel
/// ([openDefaultDraftStore]) — resolved asynchronously at startup,
/// with a loading state and an honest error state. There is no
/// temp fallback on mobile; if resolution fails, no draft is
/// written anywhere until it succeeds.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.store,
    this.storeLoader,
    this.clock,
    this.shareService,
    this.crashStore,
  });

  /// Injectable for tests; defaults to [openDefaultDraftStore]
  /// (app-support drafts on mobile, desktop rules otherwise).
  final DraftStore? store;

  /// Injectable async store resolution for tests; defaults to
  /// [openDefaultDraftStore].
  final Future<DraftStore> Function()? storeLoader;

  /// Injectable clock for tests.
  final DateTime Function()? clock;

  /// Share-sheet service for template files; injected in tests.
  final ShareService? shareService;

  /// Opt-in crash-report store for Settings; null hides controls.
  final CrashReportStore? crashStore;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  DraftStore? _storeOrNull;
  AppSettingsController? _sessionSettings;
  DraftListing? _listing;
  String? _notice;
  String? _storeError;

  /// The resolved store. Only reachable from actions the loading /
  /// error states disable, so this never fires in practice.
  DraftStore get _store => _storeOrNull!;

  DateTime _now() => (widget.clock ?? DateTime.now)();
  String _newId(String prefix) =>
      '$prefix-${_now().toUtc().microsecondsSinceEpoch}';

  @override
  void initState() {
    super.initState();
    final injected = widget.store;
    if (injected != null) {
      _storeOrNull = injected;
      _listing = injected.list();
    } else {
      _resolveStore();
    }
  }

  Future<void> _resolveStore() async {
    try {
      final store =
          await (widget.storeLoader ??
              () => openDefaultDraftStore(clock: widget.clock))();
      if (!mounted) return;
      setState(() {
        _storeOrNull = store;
        _listing = store.list();
        _storeError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _storeError = '$e');
    }
  }

  void _retryStore() {
    setState(() => _storeError = null);
    _resolveStore();
  }

  void _reload([String? notice]) {
    if (!mounted || _storeOrNull == null) return;
    setState(() {
      _listing = _store.list();
      _notice = notice;
    });
  }

  /// Opens [project] in the editor with autosave wired: every editor
  /// change feeds the debounced autosaver (core policy, 2s quiet),
  /// and returning home writes an explicit save + clears autosave.
  /// No editor_screen.dart change needed — the controller is injected
  /// through its existing constructor parameter.
  Future<void> _openProject(
    core.Project project, {
    bool pickerFirst = false,
  }) async {
    final controller = EditorController(
      project: project,
      clock: widget.clock,
      // Generated proxies live in the app cache beside drafts, so
      // Settings cache clear covers them.
      proxyCacheDir: Directory('${_store.root.parent.path}/cache/proxies'),
      // Copy-mode imports live in the app media library beside
      // drafts (user data, never cache-cleared).
      mediaLibraryDir: Directory('${_store.root.parent.path}/media'),
      // Persisted export queue beside drafts (slice B): jobs
      // survive leaving the editor and app restarts.
      exportQueueStore: ExportQueueStore(
        File('${_store.root.parent.path}/export-queue.json'),
      ),
    );
    final settings = context.appSettings;
    controller.proxyEditingEnabled = settings.proxyEditing;
    controller.importModeDefault = settings.importCopiesMedia
        ? core.MediaReferenceMode.copied
        : core.MediaReferenceMode.linked;
    // Autosave setting gates the debounced snapshots; the explicit
    // save on return below happens either way.
    final autosaver = settings.autosave ? DraftAutosaver(_store) : null;
    var revision = 0;
    var lastProject = controller.project;
    void onChanged() {
      if (controller.project != lastProject) {
        lastProject = controller.project;
        autosaver?.onChanged(controller.project, ++revision);
      }
    }

    controller.addListener(onChanged);
    // Slice 19: a brand-new project starts at the media picker
    // grid (CapCut-style), not an empty editor. Backing out of
    // the picker returns home; the empty draft is already saved
    // and can be reopened from Drafts.
    if (pickerFirst) {
      final added = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => MediaPickerScreen(controller: controller),
        ),
      );
      if (!mounted) return;
      if (added == true && controller.timeline.clipCount > 0) {
        // Persist immediately: import success must survive an app
        // kill before editor exit, not only the debounced autosave.
        try {
          _store.saveProject(controller.project.touched(_now()));
        } catch (_) {
          // Editor-return save below still runs; autosave covers gap.
        }
      }
      if (added != true && controller.timeline.clipCount == 0) {
        controller.removeListener(onChanged);
        autosaver?.dispose();
        controller.dispose();
        _reload();
        return;
      }
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditorScreen(
          controller: controller,
          onSaveAsTemplate: (name) async {
            try {
              final template = userTemplateFromProject(
                controller.project,
                id: _newId('template'),
                name: name,
                now: _now(),
              );
              _store.saveUserTemplate(template);
              return 'Saved template "${template.name}" — find it '
                  'under Templates → Your templates.';
            } catch (e) {
              return 'Could not save template: $e';
            }
          },
        ),
      ),
    );
    controller.removeListener(onChanged);
    try {
      _store.saveProject(controller.project.touched(_now()));
      // saveProject already clears autosaves it covers; never
      // discard a snapshot newer than the project just saved.
      final pending = _store.readAutosave(controller.project.id);
      if (pending == null ||
          !pending.savedAt.isAfter(controller.project.modifiedAt.toUtc())) {
        _store.discardAutosave(controller.project.id);
      }
      autosaver?.dispose();
      _reload('Saved "${controller.project.name}" to drafts.');
    } catch (e) {
      _reload('Could not save draft: $e');
    }
    controller.dispose();
  }

  Future<void> _newProject() async {
    if (_storeOrNull == null) return;
    final project = newEmptyProject(id: _newId('project'), now: _now());
    try {
      // Save before opening: the draft exists even if the app dies
      // in the editor, and autosave recovery can build on it.
      _store.saveProject(project);
    } catch (e) {
      _reload('Could not create draft: $e');
      return;
    }
    await _openProject(project, pickerFirst: true);
  }

  Future<void> _openDraft(DraftSummary draft) async {
    try {
      // A newer intact autosave is the real draft (kill before
      // editor-exit save); opening the stale explicit save and
      // closing it would destroy the recovery snapshot.
      final explicit = _store.loadProject(draft.project.id);
      final autosave = _store.readAutosave(draft.project.id);
      final project =
          autosave != null &&
              autosave.savedAt.isAfter(explicit.modifiedAt.toUtc())
          ? _store.restoreAutosave(draft.project.id)
          : explicit;
      await _openProject(project);
    } catch (e) {
      _reload('Could not open draft: $e');
    }
  }

  Future<void> _useTemplate(assets.TemplateDef template) async {
    final project = projectFromTemplate(
      template,
      id: _newId('project'),
      now: _now(),
    );
    try {
      _store.saveProject(project);
    } catch (e) {
      _reload('Could not create template draft: $e');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(); // close templates screen
    await _openProject(project);
  }

  Future<void> _useUserTemplate(UserTemplate template) async {
    // Re-install any bundled own-music loops the template references
    // so its music clips play/export on this device.
    final installed = <String, String>{};
    try {
      if (template.bundledMusicIds.isNotEmpty) {
        final tracks = await loadLibraryMusic();
        final dir = await resolveMusicDirectory(
          draftsDirectory: () async => _store.root,
        );
        for (final track in tracks) {
          if (template.bundledMusicIds.contains(track.id)) {
            installed[track.id] = (await installBundledMusic(
              track,
              musicDirectory: dir,
            )).path;
          }
        }
      }
    } catch (e) {
      _reload('Template music could not be installed: $e');
      return;
    }
    final project = template.instantiate(
      id: _newId('project'),
      now: _now(),
      installedMusicPaths: installed,
    );
    try {
      _store.saveProject(project);
    } catch (e) {
      _reload('Could not create template draft: $e');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(); // close templates screen
    await _openProject(project);
  }

  /// Writes [template] as a shareable `.tongcut-template.json`
  /// file in the home directory (sanitised snapshot: no media, no
  /// device paths — see user_template.dart).
  File _exportTemplateFile(UserTemplate template) {
    final home = Platform.environment['HOME'] ?? _store.root.parent.path;
    final safeName = template.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
    return _store.exportUserTemplateFile(
      template,
      '$home/$safeName${UserTemplate.fileExtension}',
    );
  }

  void _openTemplates() {
    if (_storeOrNull == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TemplatesScreen(
          onUseTemplate: _useTemplate,
          userTemplates: _store.listUserTemplates().templates,
          onUseUserTemplate: _useUserTemplate,
          onExportUserTemplate: (template) async {
            try {
              final file = _exportTemplateFile(template);
              return 'Template file exported to ${file.path} — share '
                  'that file; it contains no media or device paths.';
            } catch (e) {
              return 'Template export failed: $e';
            }
          },
          onShareUserTemplate: (template) async {
            try {
              final file = _exportTemplateFile(template);
              final service = widget.shareService ?? PlatformShareService();
              final result = await service.shareFile(
                file.path,
                subject: 'TongCut template: ${template.name}',
                text:
                    'A TongCut template (no media inside — import '
                    'it in TongCut Templates).',
              );
              return result.message;
            } catch (e) {
              return 'Template share failed: $e';
            }
          },
          onDeleteUserTemplate: (template) {
            _store.deleteUserTemplate(template.id);
          },
          onImportUserTemplate: (path) async {
            try {
              final imported = _store.importUserTemplateFile(
                path,
                newId: _newId('template'),
              );
              return (
                'Imported template "${imported.name}".',
                _store.listUserTemplates().templates,
              );
            } catch (e) {
              return (
                'Template import failed: $e',
                _store.listUserTemplates().templates,
              );
            }
          },
        ),
      ),
    );
  }

  Future<void> _saveDraftAsTemplate(DraftSummary draft) async {
    final controller = TextEditingController(text: draft.project.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Save as template')),
        content: TextField(
          key: const Key('draft-save-template-field'),
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: context.t('Template name')),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr(L10nKey.cancel)),
          ),
          FilledButton(
            key: const Key('draft-save-template-confirm'),
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(context.t('Save template')),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      final template = userTemplateFromProject(
        _store.loadProject(draft.project.id),
        id: _newId('template'),
        name: name,
        now: _now(),
      );
      _store.saveUserTemplate(template);
      _reload(
        'Saved template "${template.name}" — find it under '
        'Templates → Your templates.',
      );
    } catch (e) {
      _reload('Could not save template: $e');
    }
  }

  void _openPhoto() {
    if (_storeOrNull == null) return;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(builder: (_) => PhotoScreen(store: _store)),
        )
        .then((_) => _reload());
  }

  Future<void> _restoreRecovery(RecoveryCandidate candidate) async {
    try {
      final project = _store.restoreAutosave(candidate.project.id);
      _reload('Recovered "${project.name}" from autosave.');
      await _openProject(project);
    } catch (e) {
      _reload('Recovery failed: $e');
    }
  }

  Future<void> _renameDraft(DraftSummary draft) async {
    final controller = TextEditingController(text: draft.project.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Rename draft')),
        content: TextField(
          key: const Key('draft-rename-field'),
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: context.t('Name')),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr(L10nKey.cancel)),
          ),
          FilledButton(
            key: const Key('draft-rename-confirm'),
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(context.tr(L10nKey.rename)),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      _store.renameProject(draft.project.id, name);
      _reload('Renamed draft to "${name.trim()}".');
    } catch (e) {
      _reload('Rename failed: $e');
    }
  }

  /// Shown while the drafts directory resolves (mobile
  /// app-support via the platform channel), or when it failed:
  /// honest error + retry, never a silent temp fallback.
  Widget _draftsGate() {
    final error = _storeError;
    return Center(
      key: Key(error == null ? 'home-drafts-loading' : 'home-drafts-error'),
      child: Padding(
        padding: const EdgeInsets.all(TcSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error == null) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: TcSpacing.md),
              Text(
                context.t('Opening your drafts…'),
                style: TcType.bodySecondary,
                textAlign: TextAlign.center,
              ),
            ] else ...[
              const Icon(
                Icons.folder_off_outlined,
                size: 40,
                color: TcColors.matteLemon,
              ),
              const SizedBox(height: TcSpacing.sm),
              Text(
                context.t('Drafts could not be opened. {0}', [error]),
                style: TcType.bodySecondary,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: TcSpacing.md),
              FilledButton(
                key: const Key('home-drafts-retry'),
                onPressed: _retryStore,
                child: Text(context.tr(L10nKey.retry)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = TcBreakpoints.of(context);
    final listing = _listing;
    final Widget content = listing == null
        ? _draftsGate()
        : _HomeContent(
            layout: layout,
            listing: listing,
            notice: _notice,
            draftsRoot: _store.root.path,
            onNewProject: _newProject,
            onTemplates: _openTemplates,
            onPhoto: _openPhoto,
            onOpenDraft: _openDraft,
            onRenameDraft: _renameDraft,
            onDuplicateDraft: (draft) {
              try {
                final copy = _store.duplicateProject(
                  draft.project.id,
                  newId: _newId('project'),
                );
                _reload('Duplicated as "${copy.name}".');
              } catch (e) {
                _reload('Duplicate failed: $e');
              }
            },
            onSaveDraftAsTemplate: _saveDraftAsTemplate,
            onDeleteDraft: (draft) {
              _store.deleteProject(draft.project.id);
              _reload('Deleted "${draft.project.name}".');
            },
            onRestoreRecovery: _restoreRecovery,
            onDiscardRecovery: (candidate) {
              _store.discardAutosave(candidate.project.id);
              _reload('Discarded autosave for "${candidate.project.name}".');
            },
            onDeleteCorrupt: (corrupt) {
              if (corrupt.file.existsSync()) corrupt.file.deleteSync();
              _reload('Deleted unreadable file ${corrupt.fileName}.');
            },
          );

    return Scaffold(
      key: Key('home-${layout.name}'),
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.movie_creation, color: TcColors.matteLemon),
            SizedBox(width: TcSpacing.sm),
            Semantics(
              header: true,
              child: Text(context.t('TongCut'), style: TcType.headline),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('home-settings'),
            icon: const Icon(Icons.settings_outlined),
            tooltip: context.tr(L10nKey.settings),
            onPressed: () {
              final localeController =
                  TongCutLocaleScope.maybeOf(context) ?? AppLocaleController();
              final settingsController =
                  TongCutSettingsScope.maybeOf(context) ??
                  (_sessionSettings ??= AppSettingsController());
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(
                    localeController: localeController,
                    settingsController: settingsController,
                    draftsRoot: _storeOrNull?.root,
                    crashStore: widget.crashStore,
                    shareService: widget.shareService,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: layout.isDesktop
          ? Row(
              children: [
                _SideNav(
                  onNewProject: _newProject,
                  onTemplates: _openTemplates,
                  onPhoto: _openPhoto,
                ),
                const VerticalDivider(width: 1),
                Expanded(child: content),
              ],
            )
          : content,
      bottomNavigationBar: layout.isPhone
          ? NavigationBar(
              backgroundColor: TcColors.carbon700,
              selectedIndex: 0,
              onDestinationSelected: (i) {
                if (i == 1) _openTemplates();
                if (i == 2) _openPhoto();
              },
              destinations: [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home),
                  label: context.tr(L10nKey.home),
                ),
                NavigationDestination(
                  icon: Icon(Icons.dashboard_customize_outlined),
                  label: context.tr(L10nKey.templates),
                ),
                NavigationDestination(
                  icon: Icon(Icons.photo_outlined),
                  label: context.t('Photo'),
                ),
              ],
            )
          : null,
    );
  }
}

class _SideNav extends StatelessWidget {
  const _SideNav({
    required this.onNewProject,
    required this.onTemplates,
    required this.onPhoto,
  });

  final VoidCallback onNewProject;
  final VoidCallback onTemplates;
  final VoidCallback onPhoto;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const Key('home-side-nav'),
      width: 220,
      child: ListView(
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          FilledButton.icon(
            onPressed: onNewProject,
            icon: const Icon(Icons.add),
            label: Text(context.t('New project')),
          ),
          const SizedBox(height: TcSpacing.lg),
          ListTile(
            leading: const Icon(Icons.home, color: TcColors.matteLemon),
            title: Text(context.tr(L10nKey.home)),
            selected: true,
          ),
          ListTile(
            leading: const Icon(Icons.dashboard_customize_outlined),
            title: Text(context.tr(L10nKey.templates)),
            onTap: onTemplates,
          ),
          ListTile(
            leading: const Icon(Icons.photo_outlined),
            title: Text(context.t('Photo editor')),
            onTap: onPhoto,
          ),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(context.tr(L10nKey.projects)),
            subtitle: Text(context.t('Your drafts, below')),
          ),
        ],
      ),
    );
  }
}

class _HomeContent extends StatelessWidget {
  const _HomeContent({
    required this.layout,
    required this.listing,
    required this.notice,
    required this.draftsRoot,
    required this.onNewProject,
    required this.onTemplates,
    required this.onPhoto,
    required this.onOpenDraft,
    required this.onRenameDraft,
    required this.onDuplicateDraft,
    required this.onSaveDraftAsTemplate,
    required this.onDeleteDraft,
    required this.onRestoreRecovery,
    required this.onDiscardRecovery,
    required this.onDeleteCorrupt,
  });

  final TcLayout layout;
  final DraftListing listing;
  final String? notice;
  final String draftsRoot;
  final VoidCallback onNewProject;
  final VoidCallback onTemplates;
  final VoidCallback onPhoto;
  final void Function(DraftSummary) onOpenDraft;
  final void Function(DraftSummary) onRenameDraft;
  final void Function(DraftSummary) onDuplicateDraft;
  final void Function(DraftSummary) onSaveDraftAsTemplate;
  final void Function(DraftSummary) onDeleteDraft;
  final void Function(RecoveryCandidate) onRestoreRecovery;
  final void Function(RecoveryCandidate) onDiscardRecovery;
  final void Function(CorruptDraftFile) onDeleteCorrupt;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.all(layout.pagePadding),
      children: [
        Text(context.t('Offline premium video editor'), style: TcType.display),
        const SizedBox(height: TcSpacing.xs),
        Text(
          context.t(
            'Android · iOS · Windows · macOS · Linux — no watermark, no account needed.',
          ),
          style: TcType.bodySecondary,
        ),
        if (notice != null) ...[
          const SizedBox(height: TcSpacing.md),
          Text(
            notice!,
            key: const Key('home-notice'),
            style: TcType.bodySecondary,
          ),
        ],
        const SizedBox(height: TcSpacing.lg),
        Wrap(
          spacing: TcSpacing.md,
          runSpacing: TcSpacing.md,
          children: [
            _EntryCard(
              key: const Key('entry-new-project'),
              icon: Icons.add_circle_outline,
              title: context.tr(L10nKey.newProject),
              subtitle: context.t('Creates a saved draft'),
              accent: true,
              onTap: onNewProject,
            ),
            _EntryCard(
              key: const Key('entry-templates'),
              icon: Icons.dashboard_customize_outlined,
              title: context.tr(L10nKey.templates),
              subtitle: context.t('Own pack (20) + your templates'),
              onTap: onTemplates,
            ),
            _EntryCard(
              key: const Key('entry-photo'),
              icon: Icons.photo_outlined,
              title: context.t('Photo editor'),
              subtitle: context.t('Crop, filters, collage'),
              onTap: onPhoto,
            ),
          ],
        ),
        for (final candidate in listing.recovery) ...[
          const SizedBox(height: TcSpacing.md),
          Card(
            key: Key('recovery-${candidate.project.id}'),
            child: ListTile(
              leading: const Icon(Icons.restore, color: TcColors.matteLemon),
              title: Text(
                context.t('Recover "{0}"?', [candidate.project.name]),
              ),
              subtitle: Text(
                context.t('Autosave from {0} is newer than {1}.', [
                  candidate.snapshot.savedAt.toLocal(),
                  candidate.hasExplicitDraft
                      ? context.t('the last saved draft')
                      : context.t('any saved draft (crash before first save)'),
                ]),
              ),
              trailing: Wrap(
                spacing: TcSpacing.xs,
                children: [
                  TextButton(
                    key: Key('recovery-discard-${candidate.project.id}'),
                    onPressed: () => onDiscardRecovery(candidate),
                    child: Text(context.tr(L10nKey.discard)),
                  ),
                  FilledButton(
                    key: Key('recovery-restore-${candidate.project.id}'),
                    onPressed: () => onRestoreRecovery(candidate),
                    child: Text(context.t('Restore')),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: TcSpacing.xl),
        Row(
          children: [
            Text(context.t('Drafts'), style: TcType.headline),
            const SizedBox(width: TcSpacing.sm),
            Chip(label: Text(context.t('{0} saved', [listing.drafts.length]))),
          ],
        ),
        const SizedBox(height: TcSpacing.xs),
        Text(
          context.t(
            'Real .tongcut projects in {0} — autosaved while editing, saved on exit.',
            [draftsRoot],
          ),
          style: TcType.bodySecondary,
        ),
        const SizedBox(height: TcSpacing.md),
        if (listing.drafts.isEmpty)
          Card(
            key: Key('drafts-empty'),
            child: Padding(
              padding: EdgeInsets.all(TcSpacing.lg),
              child: Column(
                children: [
                  Icon(
                    Icons.folder_open_outlined,
                    size: 40,
                    color: TcColors.textMuted,
                  ),
                  SizedBox(height: TcSpacing.sm),
                  Text(
                    context.t(
                      'No drafts yet. Start a new project or use a template — it will be saved here.',
                    ),
                    style: TcType.bodySecondary,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          )
        else
          GridView.builder(
            key: const Key('drafts-grid'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: layout.gridColumns,
              crossAxisSpacing: TcSpacing.md,
              mainAxisSpacing: TcSpacing.md,
              childAspectRatio: 0.85,
            ),
            itemCount: listing.drafts.length,
            itemBuilder: (context, i) {
              final draft = listing.drafts[i];
              return _DraftCard(
                draft: draft,
                onOpen: () => onOpenDraft(draft),
                onRename: () => onRenameDraft(draft),
                onDuplicate: () => onDuplicateDraft(draft),
                onSaveAsTemplate: () => onSaveDraftAsTemplate(draft),
                onDelete: () => onDeleteDraft(draft),
              );
            },
          ),
        for (final corrupt in listing.corrupt) ...[
          const SizedBox(height: TcSpacing.md),
          Card(
            key: Key('corrupt-${corrupt.fileName}'),
            child: ListTile(
              leading: const Icon(
                Icons.broken_image_outlined,
                color: TcColors.matteLemon,
              ),
              title: Text(context.t('Unreadable: {0}', [corrupt.fileName])),
              subtitle: Text(corrupt.error),
              trailing: IconButton(
                key: Key('corrupt-delete-${corrupt.fileName}'),
                icon: const Icon(Icons.delete_outline),
                tooltip: context.t('Delete unreadable file'),
                onPressed: () => onDeleteCorrupt(corrupt),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.accent = false,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 160,
      child: Card(
        color: accent ? TcColors.matteLemon : null,
        child: InkWell(
          borderRadius: BorderRadius.circular(TcRadius.lg),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(TcSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  icon,
                  size: 32,
                  color: accent ? TcColors.onMatteLemon : TcColors.matteLemon,
                ),
                const SizedBox(height: TcSpacing.sm),
                Text(
                  title,
                  style: TcType.title.copyWith(
                    color: accent ? TcColors.onMatteLemon : null,
                  ),
                ),
                Text(
                  subtitle,
                  style: TcType.caption.copyWith(
                    color: accent ? TcColors.onMatteLemon : null,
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

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.draft,
    required this.onOpen,
    required this.onRename,
    required this.onDuplicate,
    required this.onSaveAsTemplate,
    required this.onDelete,
  });

  final DraftSummary draft;
  final VoidCallback onOpen;
  final VoidCallback onRename;
  final VoidCallback onDuplicate;
  final VoidCallback onSaveAsTemplate;
  final VoidCallback onDelete;

  String get _durationLabel {
    final seconds = draft.project.duration.inMilliseconds / 1000;
    return seconds == 0 ? 'empty timeline' : '${seconds.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final project = draft.project;
    return Card(
      key: Key('draft-${project.id}'),
      child: InkWell(
        borderRadius: BorderRadius.circular(TcRadius.lg),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(TcSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Center(
                  child: AspectRatio(
                    aspectRatio: project.canvas.aspectRatio.clamp(0.4, 2.5),
                    child: Container(
                      decoration: BoxDecoration(
                        color: TcColors.carbon600,
                        borderRadius: BorderRadius.circular(TcRadius.md),
                        border: Border.all(color: TcColors.carbon500),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.movie_outlined,
                        size: 32,
                        color: TcColors.matteLemon,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: TcSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      project.name,
                      style: TcType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  PopupMenuButton<String>(
                    key: Key('draft-menu-${project.id}'),
                    tooltip: context.t('Draft actions'),
                    onSelected: (action) {
                      if (action == 'rename') onRename();
                      if (action == 'duplicate') onDuplicate();
                      if (action == 'save-template') onSaveAsTemplate();
                      if (action == 'delete') onDelete();
                    },
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text(context.t('Rename')),
                      ),
                      PopupMenuItem(
                        value: 'duplicate',
                        child: Text(context.t('Duplicate')),
                      ),
                      PopupMenuItem(
                        value: 'save-template',
                        child: Text(context.t('Save as template')),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(context.t('Delete')),
                      ),
                    ],
                  ),
                ],
              ),
              Text(
                context.t('{0}×{1} · {2} · {3} clips', [
                  project.canvas.width,
                  project.canvas.height,
                  _durationLabel,
                  draft.clipCount,
                ]),
                style: TcType.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                context.t('Edited {0}', [project.modifiedAt.toLocal()]),
                style: TcType.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
